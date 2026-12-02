import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../account/account_support.dart';
import 'admin_block.dart';
import 'login_support.dart';

enum _Phase { idle, busy, success }

/// Content of the sheet for a sign-in code that asks for administrator access to the whole
/// server: a prominent warning, who is asking, how long is left, and approve / reject with a
/// second confirmation. When this phone cannot decide, it explains why instead of offering the
/// buttons.
class AdminLoginConfirmSheet extends StatefulWidget {
  const AdminLoginConfirmSheet({super.key, required this.login, this.now});

  final QrWebLogin login;

  /// Clock used for the countdown; tests replace it.
  final DateTime Function()? now;

  @override
  State<AdminLoginConfirmSheet> createState() => _AdminLoginConfirmSheetState();
}

class _AdminLoginConfirmSheetState extends State<AdminLoginConfirmSheet> {
  _Phase _phase = _Phase.idle;
  KdError? _error;

  /// The server refused this session as an approver, whatever the phone believed.
  bool _serverRefused = false;
  Timer? _tick;
  Timer? _autoClose;
  StreamSubscription<AccountUser?>? _account;

  DateTime _now() => (widget.now ?? DateTime.now)();
  Duration get _remaining => widget.login.expiresAt.difference(_now());
  bool get _expired => _remaining <= Duration.zero;

  AccountUser? get _user => accountServiceOrNull()?.currentUser;

  AdminBlock? get _block => adminBlockFor(_user, refused: _serverRefused);

  /// An error after which trying again cannot help.
  bool get _ended => _error?.code == KdErrorCode.qrExpired;

  @override
  void initState() {
    super.initState();
    // The sheet follows the account: turning two-step verification on, or signing in again,
    // changes what it may offer, and a new sign-in is a new chance with the server.
    _account = accountServiceOrNull()?.userChanges.listen((_) {
      if (mounted) setState(() => _serverRefused = false);
    });
    if (!_expired) {
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        if (_expired) _tick?.cancel();
        setState(() {});
      });
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    _autoClose?.cancel();
    unawaited(_account?.cancel());
    super.dispose();
  }

  /// Asks once more, in a dialog over the sheet: tapping the sheet's button twice in a row must
  /// not be enough to hand over the server.
  Future<void> _confirmAndApprove() async {
    final l = context.l10n;
    final ip = widget.login.clientIp;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => KdDialog(
        title: l.scanAdminConfirmTitle,
        icon: Icons.admin_panel_settings_outlined,
        tone: KdTone.warning,
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: Text(l.actionCancel)),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(l.scanAdminApprove),
          ),
        ],
        child: Text(
          ip == null || ip.isEmpty ? l.scanAdminConfirmBodyNoIp : l.scanAdminConfirmBody(ip),
          style: Theme.of(dialog).textTheme.bodyMedium!.copyWith(color: dialog.kd.textSecondary),
        ),
      ),
    );
    if (confirmed == true && mounted) await _approve();
  }

  Future<void> _approve() async {
    setState(() {
      _phase = _Phase.busy;
      _error = null;
    });
    try {
      await KubeDeskClient.instance.approveWebLogin(widget.login.requestId);
      if (!mounted) return;
      setState(() => _phase = _Phase.success);
      unawaited(HapticFeedback.mediumImpact());
      _autoClose = Timer(const Duration(milliseconds: 1600), _finish);
    } on KdError catch (e) {
      if (!mounted) return;
      setState(() {
        _phase = _Phase.idle;
        if (e.code == KdErrorCode.qrApproverUntrusted) {
          _serverRefused = true;
        } else {
          _error = e;
        }
      });
    }
  }

  void _finish() {
    if (mounted) Navigator.of(context).pop(LoginOutcome.approved);
  }

  Future<void> _reject() async {
    final navigator = Navigator.of(context);
    try {
      await KubeDeskClient.instance.rejectWebLogin(widget.login.requestId);
    } on KdError {
      // Declining is best effort: the code expires by itself.
    }
    navigator.pop(LoginOutcome.rejected);
  }

  String _errorText(KdError e) {
    final l = context.l10n;
    return switch (e.code) {
      KdErrorCode.qrExpired => l.scanLoginErrorExpired,
      KdErrorCode.notSignedIn => l.scanLoginErrorNotSignedIn,
      KdErrorCode.network => l.scanLoginErrorNetwork,
      _ => l.scanLoginErrorGeneric(e.code),
    };
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;

    if (_phase == _Phase.success) return _success(context);

    final login = widget.login;
    final block = _block;
    final busy = _phase == _Phase.busy;
    final canApprove = !busy && block == null && !_expired && !_ended;
    final ip = login.clientIp;
    final agent = login.userAgent;
    return PopScope(
      canPop: !busy,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (block != null) AdminBlockNotice(block: block) else const _AdminWarning(),
                  const SizedBox(height: KdTokens.s16),
                  KdListGroup(
                    children: [
                      _DetailRow(
                        icon: Icons.public_rounded,
                        label: l.scanAdminIp,
                        value: ip,
                        unknown: l.scanAdminUnknown,
                      ),
                      _DetailRow(
                        icon: Icons.language_rounded,
                        label: l.scanLoginClient,
                        value: agent,
                        unknown: l.scanAdminUnknown,
                        small: true,
                      ),
                      if (login.serverAddress.isNotEmpty)
                        KdNavRow(
                          icon: Icons.dns_outlined,
                          title: login.serverAddress,
                          subtitle: l.scanLoginServer,
                        ),
                      KdNavRow(
                        icon: Icons.person_outline_rounded,
                        title: _user == null ? '—' : accountLabel(_user!),
                        subtitle: l.scanLoginAccount,
                      ),
                    ],
                  ),
                  const SizedBox(height: KdTokens.s12),
                  if (_expired)
                    KdBanner(tone: KdTone.warning, title: l.scanLoginExpired)
                  else
                    Row(
                      children: [
                        Icon(Icons.timer_outlined, size: 18, color: t.textTertiary),
                        const SizedBox(width: KdTokens.s8),
                        Expanded(
                          child: Text(
                            l.scanLoginExpiresIn(formatRemaining(_remaining)),
                            style: text.bodyMedium!.copyWith(
                              color: t.textSecondary,
                              fontFeatures: KdTheme.tabularFigures,
                            ),
                          ),
                        ),
                      ],
                    ),
                  if (_error != null) ...[
                    const SizedBox(height: KdTokens.s12),
                    KdBanner(
                      tone: KdTone.danger,
                      title: l.scanLoginErrorTitle,
                      message: _errorText(_error!),
                    ),
                  ],
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
            child: block != null
                ? AdminBlockButtons(block: block)
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      FilledButton(
                        onPressed: canApprove ? _confirmAndApprove : null,
                        child: busy
                            ? Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: t.textTertiary,
                                    ),
                                  ),
                                  const SizedBox(width: KdTokens.s8),
                                  Text(l.scanLoginApproving),
                                ],
                              )
                            : Text(
                                _error != null && !_ended ? l.actionRetry : l.scanAdminApprove,
                              ),
                      ),
                      const SizedBox(height: KdTokens.s8),
                      OutlinedButton(
                        onPressed: busy ? null : _reject,
                        child: Text(l.scanLoginReject),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _success(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(color: t.successSoft, shape: BoxShape.circle),
            child: Icon(Icons.check_rounded, size: 36, color: t.success),
          ),
          const SizedBox(height: KdTokens.s16),
          Text(
            l.scanAdminDone,
            style: text.titleLarge!.copyWith(color: t.textPrimary),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: KdTokens.s4),
          Text(
            l.scanAdminDoneBody,
            style: text.bodyMedium!.copyWith(color: t.textSecondary),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: KdTokens.s24),
          SizedBox(
            width: double.infinity,
            child: FilledButton(onPressed: _finish, child: Text(l.actionDone)),
          ),
        ],
      ),
    );
  }
}

/// The notice that has to be impossible to miss: approving hands over the whole server.
class _AdminWarning extends StatelessWidget {
  const _AdminWarning();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      child: Container(
        padding: const EdgeInsets.all(KdTokens.s16),
        decoration: BoxDecoration(
          color: t.warningSoft,
          borderRadius: BorderRadius.circular(KdTokens.rCard),
          border: Border.all(color: t.warning.withValues(alpha: 0.5), width: 1.5),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.admin_panel_settings_outlined, size: 28, color: t.warning),
            const SizedBox(width: KdTokens.s12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l.scanAdminWarnTitle,
                    style: text.titleMedium!.copyWith(
                      color: t.textPrimary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: KdTokens.s4),
                  Text(
                    l.scanAdminWarnBody,
                    style: text.bodyMedium!.copyWith(color: t.textSecondary),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One fact about the requester. A missing value is said out loud, because not knowing where a
/// request comes from matters to the person deciding.
class _DetailRow extends StatelessWidget {
  const _DetailRow({
    required this.icon,
    required this.label,
    required this.value,
    required this.unknown,
    this.small = false,
  });

  final IconData icon;
  final String label;
  final String? value;
  final String unknown;

  /// Long values such as a browser's identification string use a smaller type size.
  final bool small;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final known = value != null && value!.trim().isNotEmpty;
    final base = small ? text.bodySmall! : text.bodyLarge!;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 56),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: KdTokens.s8),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: KdTone.neutral.background(t),
                borderRadius: BorderRadius.circular(KdTokens.rControl - 2),
              ),
              child: Icon(icon, size: 20, color: t.textSecondary),
            ),
            const SizedBox(width: KdTokens.s12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    known ? value!.trim() : unknown,
                    style: base.copyWith(
                      fontWeight: small ? FontWeight.w400 : FontWeight.w500,
                      color: known ? t.textPrimary : t.textTertiary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(label, style: text.bodySmall!.copyWith(color: t.textTertiary)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
