import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'connect_errors.dart';

/// Modal progress dialog shown while a connection is being established.
class ConnectingDialog extends StatelessWidget {
  const ConnectingDialog({
    super.key,
    required this.peerId,
    required this.stage,
    required this.onCancel,
    this.onUsePassword,
    this.notice,
  });

  final String peerId;

  /// Handshake stage reported by the core.
  final ValueListenable<SessionStateKind> stage;
  final VoidCallback onCancel;

  /// Offers "Use a password instead" while the other side is asked to confirm.
  final VoidCallback? onUsePassword;

  /// Something the user should know about this attempt, shown above the progress.
  final String? notice;

  static String stageText(AppLocalizations l, SessionStateKind s) => switch (s) {
    SessionStateKind.connecting => l.connectStageConnecting,
    SessionStateKind.authenticating => l.connectStageAuthenticating,
    SessionStateKind.waitingApproval => l.connectStageWaiting,
    _ => l.connectStageConnecting,
  };

  static int stageIndex(SessionStateKind s) => switch (s) {
    SessionStateKind.connecting => 0,
    SessionStateKind.authenticating => 1,
    _ => 2,
  };

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): onCancel},
      child: KdDialog(
        title: l.connectProgressTitle(peerId),
        icon: Icons.cast_connected_rounded,
        maxWidth: 440,
        actions: [
          OutlinedButton(autofocus: true, onPressed: onCancel, child: Text(l.actionCancel)),
        ],
        child: ValueListenableBuilder<SessionStateKind>(
          valueListenable: stage,
          builder: (context, s, _) {
            final index = stageIndex(s);
            final waiting = s == SessionStateKind.waitingApproval;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (notice != null) ...[
                  KdBanner(tone: KdTone.warning, title: notice!),
                  const SizedBox(height: KdTokens.s16),
                ],
                AnimatedSwitcher(
                  duration: KdTokens.medium,
                  switchInCurve: KdTokens.curve,
                  child: Text(
                    stageText(l, s),
                    key: ValueKey(s),
                    style: text.titleSmall!.copyWith(color: t.textPrimary),
                  ),
                ),
                const SizedBox(height: KdTokens.s12),
                Row(
                  children: [
                    for (var i = 0; i < 3; i++) ...[
                      if (i > 0) const SizedBox(width: KdTokens.s4),
                      Expanded(
                        child: AnimatedContainer(
                          duration: KdTokens.medium,
                          height: 4,
                          decoration: BoxDecoration(
                            color: i <= index ? t.accent : t.surfaceSunken,
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: KdTokens.s12),
                if (waiting) ...[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.info_outline_rounded, size: 16, color: t.textTertiary),
                      const SizedBox(width: KdTokens.s8),
                      Expanded(
                        child: Text(
                          l.connectStageWaitingHint,
                          style: text.bodyMedium!.copyWith(color: t.textSecondary),
                        ),
                      ),
                    ],
                  ),
                  if (onUsePassword != null) ...[
                    const SizedBox(height: KdTokens.s8),
                    TextButton.icon(
                      key: const ValueKey('use-password'),
                      onPressed: onUsePassword,
                      icon: const Icon(Icons.lock_outline_rounded, size: 16),
                      label: Text(l.connectSwitchToPassword),
                    ),
                  ],
                ] else
                  const KdProgressBar(value: null),
                const SizedBox(height: KdTokens.s8),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// What the user chose in [ConnectErrorDialog].
enum ConnectErrorAction { close, retry, openSettings }

/// Explains a failed attempt and offers the next step.
class ConnectErrorDialog extends StatelessWidget {
  const ConnectErrorDialog({
    super.key,
    required this.info,
    this.onAction,
    this.retryEnabled = true,
  });

  final ConnectErrorInfo info;
  final ValueChanged<ConnectErrorAction>? onAction;
  final bool retryEnabled;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final isServerKey = info.code == KdErrorCode.serverKeyMismatch;
    final isServerDown = info.code == KdErrorCode.serverUnavailable;
    void choose(ConnectErrorAction action) {
      final handler = onAction;
      if (handler == null) {
        Navigator.pop(context, action);
      } else {
        handler(action);
      }
    }

    return KdDialog(
      title: info.title,
      icon: info.icon,
      tone: info.tone,
      maxWidth: 480,
      actions: [
        OutlinedButton(
          autofocus: !info.retryable && !isServerKey,
          onPressed: () => choose(ConnectErrorAction.close),
          child: Text(l.actionClose),
        ),
        if (isServerKey)
          FilledButton(
            autofocus: true,
            onPressed: () => choose(ConnectErrorAction.openSettings),
            child: Text(l.connectOpenServerSettings),
          ),
        if (info.retryable)
          FilledButton(
            autofocus: true,
            onPressed: retryEnabled ? () => choose(ConnectErrorAction.retry) : null,
            child: Text(l.actionRetry),
          ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(info.body, style: text.bodyLarge!.copyWith(color: t.textPrimary)),
          const SizedBox(height: KdTokens.s16),
          if (isServerKey)
            KdBanner(tone: KdTone.danger, title: info.hint)
          else
            Container(
              padding: const EdgeInsets.all(KdTokens.s12),
              decoration: BoxDecoration(
                color: t.surfaceSunken,
                borderRadius: BorderRadius.circular(KdTokens.rControl),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.lightbulb_outline_rounded, size: 18, color: t.textTertiary),
                  const SizedBox(width: KdTokens.s12),
                  Expanded(
                    child: Text(
                      info.hint,
                      style: text.bodyMedium!.copyWith(color: t.textSecondary),
                    ),
                  ),
                ],
              ),
            ),
          // The server is the one thing the user can change when it cannot be reached.
          if (isServerDown) ...[
            const SizedBox(height: KdTokens.s8),
            TextButton.icon(
              key: const ValueKey('connect-error-server-settings'),
              onPressed: () => choose(ConnectErrorAction.openSettings),
              icon: const Icon(Icons.dns_outlined, size: 18),
              label: Text(l.homeServerSettings),
            ),
          ],
        ],
      ),
    );
  }
}

/// What the user entered in [PasswordPromptDialog].
typedef PasswordEntry = ({String password, bool remember});

/// Asks for the password of the device. Pops with the entered [PasswordEntry].
/// Used both when the device asks for a password and when the user chose to
/// use one instead of waiting for confirmation.
class PasswordPromptDialog extends StatefulWidget {
  const PasswordPromptDialog({
    super.key,
    required this.peerId,
    required this.wasWrong,
    this.canRemember = false,
    this.notice,
    this.onAnswer,
  });

  final String peerId;

  /// True when a password was already tried and refused.
  final bool wasWrong;

  /// Shows the option to remember the password on this device.
  final bool canRemember;

  /// Something the user should know before typing, e.g. that a saved password stopped working.
  final String? notice;
  final ValueChanged<PasswordEntry?>? onAnswer;

  @override
  State<PasswordPromptDialog> createState() => _PasswordPromptDialogState();
}

class _PasswordPromptDialogState extends State<PasswordPromptDialog> {
  final TextEditingController _controller = TextEditingController();
  bool _obscure = true;
  bool _remember = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (_controller.text.isEmpty) return;
    final PasswordEntry entry = (password: _controller.text, remember: _remember);
    _answer(entry);
  }

  void _answer(PasswordEntry? entry) {
    final handler = widget.onAnswer;
    if (handler == null) {
      Navigator.pop(context, entry);
    } else {
      handler(entry);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final info = describeConnectError(
      l,
      const KdError(KdErrorCode.wrongPassword),
      peerId: widget.peerId,
      passwordSupplied: widget.wasWrong,
    );
    return KdDialog(
      title: info.title,
      icon: widget.wasWrong ? Icons.lock_reset_rounded : Icons.lock_outline_rounded,
      tone: widget.wasWrong ? KdTone.warning : KdTone.accent,
      maxWidth: 440,
      actions: [
        OutlinedButton(onPressed: () => _answer(null), child: Text(l.actionCancel)),
        ListenableBuilder(
          listenable: _controller,
          builder: (context, _) => FilledButton(
            onPressed: _controller.text.isEmpty ? null : _submit,
            child: Text(l.homeConnectButton),
          ),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.notice != null) ...[
            KdBanner(tone: KdTone.warning, title: widget.notice!),
            const SizedBox(height: KdTokens.s16),
          ],
          Text(info.body, style: text.bodyLarge!.copyWith(color: t.textPrimary)),
          const SizedBox(height: KdTokens.s4),
          Text(info.hint, style: text.bodyMedium!.copyWith(color: t.textTertiary)),
          const SizedBox(height: KdTokens.s16),
          TextField(
            controller: _controller,
            autofocus: true,
            obscureText: _obscure,
            enableSuggestions: false,
            autocorrect: false,
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              labelText: l.connectPasswordLabel,
              errorText: widget.wasWrong ? l.connectPasswordRejected : null,
              suffixIcon: KdIconButton(
                icon: _obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                tooltip: _obscure ? l.connectPasswordShow : l.connectPasswordHide,
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ),
          ),
          if (widget.canRemember) ...[
            const SizedBox(height: KdTokens.s12),
            InkWell(
              key: const ValueKey('remember-password'),
              borderRadius: BorderRadius.circular(KdTokens.rControl),
              onTap: () => setState(() => _remember = !_remember),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: KdTokens.s4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Checkbox(
                      value: _remember,
                      onChanged: (v) => setState(() => _remember = v ?? false),
                    ),
                    const SizedBox(width: KdTokens.s8),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              l.connectRememberPassword,
                              style: text.bodyMedium!.copyWith(color: t.textPrimary),
                            ),
                            Text(
                              l.connectRememberPasswordHint,
                              style: text.bodySmall!.copyWith(color: t.textTertiary),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Warning shown when the identity key of the device changed. Pops with
/// `true` only after the user ticked the confirmation box and pressed
/// "Connect anyway"; the default focus is on Cancel.
class PeerKeyChangedDialog extends StatefulWidget {
  const PeerKeyChangedDialog({super.key, required this.info, this.onAnswer});

  final ConnectErrorInfo info;
  final ValueChanged<bool?>? onAnswer;

  @override
  State<PeerKeyChangedDialog> createState() => _PeerKeyChangedDialogState();
}

class _PeerKeyChangedDialogState extends State<PeerKeyChangedDialog> {
  bool _confirmed = false;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final info = widget.info;
    void answer(bool accepted) {
      final handler = widget.onAnswer;
      if (handler == null) {
        Navigator.pop(context, accepted);
      } else {
        handler(accepted);
      }
    }

    return KdDialog(
      title: info.title,
      icon: info.icon,
      tone: KdTone.danger,
      maxWidth: 500,
      actions: [
        FilledButton(
          autofocus: true,
          onPressed: () => answer(false),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: t.danger,
            foregroundColor: scheme.onError,
            disabledBackgroundColor: t.surfaceSunken,
            disabledForegroundColor: t.textTertiary,
          ),
          onPressed: _confirmed ? () => answer(true) : null,
          child: Text(l.connectPeerKeyChangedAnyway),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          KdBanner(tone: KdTone.danger, title: info.body, message: info.hint),
          const SizedBox(height: KdTokens.s16),
          InkWell(
            borderRadius: BorderRadius.circular(KdTokens.rControl),
            onTap: () => setState(() => _confirmed = !_confirmed),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: KdTokens.s4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Checkbox(
                    value: _confirmed,
                    onChanged: (v) => setState(() => _confirmed = v ?? false),
                  ),
                  const SizedBox(width: KdTokens.s8),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Text(
                        l.connectPeerKeyChangedConfirm,
                        style: text.bodyMedium!.copyWith(color: t.textPrimary),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
