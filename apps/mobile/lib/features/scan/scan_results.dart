import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/settings_controller.dart';
import '../../util/labels.dart';
import 'admin_login_confirm.dart';
import 'login_support.dart';

export 'login_support.dart' show LoginOutcome;

/// Whether two server addresses name the same server (case and trailing
/// slashes do not matter).
bool sameServer(String a, String b) => _normalise(a) == _normalise(b);

String _normalise(String address) {
  var s = address.trim().toLowerCase();
  while (s.endsWith('/')) {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

/// Shows the sign-in confirmation; completes with the answer, or null when the
/// sheet was dismissed without one.
Future<LoginOutcome?> showLoginConfirm(BuildContext context, QrWebLogin login) =>
    showKdSheet<LoginOutcome>(
      context,
      title: login.isAdmin ? context.l10n.scanAdminTitle : context.l10n.scanLoginTitle,
      enableDrag: false,
      builder: (_) =>
          login.isAdmin ? AdminLoginConfirmSheet(login: login) : LoginConfirmSheet(login: login),
    );

/// Shows the connection confirmation; completes with true when the user wants
/// to connect.
Future<bool?> showConnectConfirm(BuildContext context, QrConnect connect) => showKdSheet<bool>(
  context,
  title: context.l10n.scanConnectTitle,
  builder: (_) => ConnectConfirmSheet(connect: connect),
);

/// Content of the sign-in sheet: who asks, with which account, for how long,
/// and the approve / reject buttons.
class LoginConfirmSheet extends StatefulWidget {
  const LoginConfirmSheet({super.key, required this.login, this.now});

  final QrWebLogin login;

  /// Clock used for the countdown; tests replace it.
  final DateTime Function()? now;

  @override
  State<LoginConfirmSheet> createState() => _LoginConfirmSheetState();
}

enum _Phase { idle, busy, success }

class _LoginConfirmSheetState extends State<LoginConfirmSheet> {
  _Phase _phase = _Phase.idle;
  KdError? _error;
  Timer? _tick;
  Timer? _autoClose;

  DateTime _now() => (widget.now ?? DateTime.now)();
  Duration get _remaining => widget.login.expiresAt.difference(_now());
  bool get _expired => _remaining <= Duration.zero;
  bool get _noAccount => widget.login.accountName == null;

  /// An error after which trying again cannot help.
  bool get _blocked =>
      _error?.code == KdErrorCode.qrExpired || _error?.code == KdErrorCode.notSignedIn;

  @override
  void initState() {
    super.initState();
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
    super.dispose();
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
        _error = e;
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
    final login = widget.login;
    final busy = _phase == _Phase.busy;

    if (_phase == _Phase.success) {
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
              l.scanLoginDone,
              style: text.titleLarge!.copyWith(color: t.textPrimary),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: KdTokens.s4),
            Text(
              l.scanLoginDoneBody,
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

    final canApprove = !busy && !_noAccount && !_expired && !_blocked;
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
                  Text(l.scanLoginBody, style: text.bodyMedium!.copyWith(color: t.textSecondary)),
                  const SizedBox(height: KdTokens.s16),
                  KdListGroup(
                    children: [
                      if (login.clientLabel.isNotEmpty)
                        KdNavRow(
                          icon: Icons.language_rounded,
                          title: login.clientLabel,
                          subtitle: l.scanLoginClient,
                        ),
                      if (login.serverAddress.isNotEmpty)
                        KdNavRow(
                          icon: Icons.dns_outlined,
                          title: login.serverAddress,
                          subtitle: l.scanLoginServer,
                        ),
                      KdNavRow(
                        icon: Icons.person_outline_rounded,
                        title: login.accountName ?? '—',
                        subtitle: l.scanLoginAccount,
                      ),
                    ],
                  ),
                  const SizedBox(height: KdTokens.s12),
                  if (!_expired)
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
                  if (_expired)
                    KdBanner(tone: KdTone.warning, title: l.scanLoginExpired)
                  else if (_noAccount)
                    KdBanner(
                      tone: KdTone.warning,
                      title: l.scanLoginNoAccountTitle,
                      message: l.scanLoginNoAccountBody,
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
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                FilledButton(
                  onPressed: canApprove ? _approve : null,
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
                      : Text(_error != null && !_blocked ? l.actionRetry : l.scanLoginApprove),
                ),
                const SizedBox(height: KdTokens.s8),
                OutlinedButton(onPressed: busy ? null : _reject, child: Text(l.scanLoginReject)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Content of the connection sheet: which device the code points to and what
/// the connection will use.
class ConnectConfirmSheet extends StatelessWidget {
  const ConnectConfirmSheet({super.key, required this.connect, this.configuredServer});

  final QrConnect connect;

  /// Server this app is set up with; defaults to the one in the settings.
  final String? configuredServer;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final server = connect.serverAddress;
    final mine = configuredServer ?? SettingsController.instance.value.serverAddress;
    final differs = server != null && server.isNotEmpty && !sameServer(server, mine);
    final hasCode = connect.password != null && connect.password!.isNotEmpty;
    return Column(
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
                Row(
                  children: [
                    Container(
                      width: 48,
                      height: 48,
                      decoration: BoxDecoration(
                        color: t.accentSoft,
                        borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
                      ),
                      child: Icon(platformIcon(connect.platform), size: 26, color: t.accent),
                    ),
                    const SizedBox(width: KdTokens.s12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            connect.peerName,
                            style: text.titleMedium!.copyWith(color: t.textPrimary),
                          ),
                          Text(
                            platformLabel(context, connect.platform),
                            style: text.bodyMedium!.copyWith(color: t.textSecondary),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: KdTokens.s16),
                KdListGroup(
                  children: [
                    KdNavRow(
                      icon: Icons.tag_rounded,
                      title: connect.peerId,
                      subtitle: l.scanConnectId,
                    ),
                    if (server != null && server.isNotEmpty)
                      KdNavRow(
                        icon: Icons.dns_outlined,
                        title: server,
                        subtitle: l.scanLoginServer,
                      ),
                  ],
                ),
                const SizedBox(height: KdTokens.s12),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      hasCode ? Icons.key_rounded : Icons.lock_outline_rounded,
                      size: 18,
                      color: hasCode ? t.success : t.textTertiary,
                    ),
                    const SizedBox(width: KdTokens.s8),
                    Expanded(
                      child: Text(
                        hasCode ? l.scanConnectOneTime : l.scanConnectNoCode,
                        style: text.bodyMedium!.copyWith(color: t.textSecondary),
                      ),
                    ),
                  ],
                ),
                if (differs) ...[
                  const SizedBox(height: KdTokens.s12),
                  KdBanner(
                    tone: KdTone.warning,
                    title: l.scanConnectServerTitle,
                    message: l.scanConnectServerBody(server),
                  ),
                ],
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: Text(l.scanConnectButton),
              ),
              const SizedBox(height: KdTokens.s8),
              OutlinedButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: Text(l.actionCancel),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Opens the sheet that takes the text of a code typed or pasted by hand;
/// completes with the trimmed text, or null when dismissed.
Future<String?> showManualEntry(BuildContext context) => showKdSheet<String>(
  context,
  title: context.l10n.scanManualTitle,
  builder: (_) => const ManualEntrySheet(),
);

class ManualEntrySheet extends StatefulWidget {
  const ManualEntrySheet({super.key});

  @override
  State<ManualEntrySheet> createState() => _ManualEntrySheetState();
}

class _ManualEntrySheetState extends State<ManualEntrySheet> {
  final TextEditingController _text = TextEditingController();

  @override
  void initState() {
    super.initState();
    _text.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final pasted = data?.text?.trim();
    if (pasted == null || pasted.isEmpty) return;
    _text.value = TextEditingValue(
      text: pasted,
      selection: TextSelection.collapsed(offset: pasted.length),
    );
  }

  void _submit() {
    final value = _text.text.trim();
    if (value.isNotEmpty) Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
            child: TextField(
              controller: _text,
              autofocus: true,
              minLines: 1,
              maxLines: 4,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.done,
              autocorrect: false,
              enableSuggestions: false,
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: l.scanManualLabel,
                hintText: l.scanManualHint,
                suffixIcon: IconButton(
                  tooltip: l.scanManualPaste,
                  icon: const Icon(Icons.content_paste_rounded),
                  onPressed: _paste,
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
          child: FilledButton(
            onPressed: _text.text.trim().isEmpty ? null : _submit,
            child: Text(l.actionContinue),
          ),
        ),
      ],
    );
  }
}
