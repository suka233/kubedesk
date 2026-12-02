import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'connect_errors.dart';

/// Icon tile and title at the top of a connection sheet.
class _SheetHeader extends StatelessWidget {
  const _SheetHeader({required this.icon, required this.tone, required this.title});

  final IconData icon;
  final KdTone tone;
  final String title;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Row(
      children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: tone.background(t),
            borderRadius: BorderRadius.circular(KdTokens.rControl),
          ),
          child: Icon(icon, size: 22, color: tone.foreground(t)),
        ),
        const SizedBox(width: KdTokens.s12),
        Expanded(child: Text(title, style: Theme.of(context).textTheme.titleLarge)),
      ],
    );
  }
}

/// Scrollable padded content of a connection sheet.
class _SheetContent extends StatelessWidget {
  const _SheetContent({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(KdTokens.s20, KdTokens.s4, KdTokens.s20, KdTokens.s20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: children,
    ),
  );
}

/// Progress of a connection attempt. Back and the Cancel button both call
/// [onCancel]; the sheet cannot be dismissed any other way.
class ConnectingSheet extends StatelessWidget {
  const ConnectingSheet({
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
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) onCancel();
      },
      child: _SheetContent(
        children: [
          _SheetHeader(
            icon: Icons.cast_connected_rounded,
            tone: KdTone.accent,
            title: l.connectProgressTitle(peerId),
          ),
          if (notice != null) ...[
            const SizedBox(height: KdTokens.s16),
            KdBanner(tone: KdTone.warning, title: notice!),
          ],
          const SizedBox(height: KdTokens.s20),
          ValueListenableBuilder<SessionStateKind>(
            valueListenable: stage,
            builder: (context, s, _) {
              final index = stageIndex(s);
              final waiting = s == SessionStateKind.waitingApproval;
              return Semantics(
                liveRegion: true,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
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
                    if (waiting)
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
                      )
                    else
                      const KdProgressBar(value: null),
                  ],
                ),
              );
            },
          ),
          const SizedBox(height: KdTokens.s24),
          if (onUsePassword != null)
            ValueListenableBuilder<SessionStateKind>(
              valueListenable: stage,
              builder: (context, s, _) => AnimatedSize(
                duration: KdTokens.medium,
                curve: KdTokens.curve,
                alignment: Alignment.topCenter,
                child: s == SessionStateKind.waitingApproval
                    ? Padding(
                        padding: const EdgeInsets.only(bottom: KdTokens.s8),
                        child: TextButton.icon(
                          key: const ValueKey('use-password'),
                          style: TextButton.styleFrom(
                            minimumSize: const Size.fromHeight(KdTokens.controlHeight),
                          ),
                          onPressed: onUsePassword,
                          icon: const Icon(Icons.lock_outline_rounded, size: 18),
                          label: Text(l.connectSwitchToPassword),
                        ),
                      )
                    : const SizedBox(width: double.infinity),
              ),
            ),
          OutlinedButton(onPressed: onCancel, child: Text(l.actionCancel)),
        ],
      ),
    );
  }
}

/// What the user chose in [ConnectErrorSheet].
enum ConnectErrorAction { close, retry, openSettings }

/// Explains a failed attempt and offers the next step.
class ConnectErrorSheet extends StatelessWidget {
  const ConnectErrorSheet({super.key, required this.info});

  final ConnectErrorInfo info;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final isServerKey = info.code == KdErrorCode.serverKeyMismatch;
    final isServerDown = info.code == KdErrorCode.serverUnavailable;
    return _SheetContent(
      children: [
        _SheetHeader(icon: info.icon, tone: info.tone, title: info.title),
        const SizedBox(height: KdTokens.s16),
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
                  child: Text(info.hint, style: text.bodyMedium!.copyWith(color: t.textSecondary)),
                ),
              ],
            ),
          ),
        const SizedBox(height: KdTokens.s24),
        if (isServerKey)
          FilledButton(
            onPressed: () => Navigator.pop(context, ConnectErrorAction.openSettings),
            child: Text(l.connectOpenServerSettings),
          ),
        if (info.retryable)
          FilledButton(
            onPressed: () => Navigator.pop(context, ConnectErrorAction.retry),
            child: Text(l.actionRetry),
          ),
        if (isServerDown) ...[
          const SizedBox(height: KdTokens.s8),
          OutlinedButton(
            key: const ValueKey('connect-error-server-settings'),
            onPressed: () => Navigator.pop(context, ConnectErrorAction.openSettings),
            child: Text(l.homeServerSettings),
          ),
        ],
        const SizedBox(height: KdTokens.s8),
        OutlinedButton(
          onPressed: () => Navigator.pop(context, ConnectErrorAction.close),
          child: Text(l.actionClose),
        ),
      ],
    );
  }
}

/// What the user entered in [PasswordSheet].
typedef PasswordEntry = ({String password, bool remember});

/// Asks for the password of the device. Pops with the entered [PasswordEntry].
/// Used both when the device asks for a password and when the user chose to
/// use one instead of waiting for confirmation.
class PasswordSheet extends StatefulWidget {
  const PasswordSheet({
    super.key,
    required this.peerId,
    required this.wasWrong,
    this.canRemember = false,
    this.notice,
  });

  final String peerId;

  /// True when a password was already tried and refused.
  final bool wasWrong;

  /// Shows the option to remember the password on this device.
  final bool canRemember;

  /// Something the user should know before typing, e.g. that a saved password stopped working.
  final String? notice;

  @override
  State<PasswordSheet> createState() => _PasswordSheetState();
}

class _PasswordSheetState extends State<PasswordSheet> {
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
    Navigator.pop(context, entry);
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
    return _SheetContent(
      children: [
        _SheetHeader(
          icon: widget.wasWrong ? Icons.lock_reset_rounded : Icons.lock_outline_rounded,
          tone: widget.wasWrong ? KdTone.warning : KdTone.accent,
          title: info.title,
        ),
        if (widget.notice != null) ...[
          const SizedBox(height: KdTokens.s16),
          KdBanner(tone: KdTone.warning, title: widget.notice!),
        ],
        const SizedBox(height: KdTokens.s16),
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
          textInputAction: TextInputAction.go,
          onSubmitted: (_) => _submit(),
          decoration: InputDecoration(
            labelText: l.connectPasswordLabel,
            errorText: widget.wasWrong ? l.connectPasswordRejected : null,
            errorMaxLines: 2,
            suffixIcon: KdIconButton(
              icon: _obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined,
              tooltip: _obscure ? l.connectPasswordShow : l.connectPasswordHide,
              size: kdMinTouchTarget,
              iconSize: 22,
              onPressed: () => setState(() => _obscure = !_obscure),
            ),
          ),
        ),
        if (widget.canRemember) ...[
          const SizedBox(height: KdTokens.s4),
          InkWell(
            key: const ValueKey('remember-password'),
            borderRadius: BorderRadius.circular(KdTokens.rControl),
            onTap: () => setState(() => _remember = !_remember),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: kdMinTouchTarget),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Checkbox(
                    value: _remember,
                    onChanged: (v) => setState(() => _remember = v ?? false),
                  ),
                  const SizedBox(width: KdTokens.s4),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: KdTokens.s8),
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
        SizedBox(height: widget.canRemember ? KdTokens.s12 : KdTokens.s20),
        ListenableBuilder(
          listenable: _controller,
          builder: (context, _) => FilledButton(
            onPressed: _controller.text.isEmpty ? null : _submit,
            child: Text(l.homeConnectButton),
          ),
        ),
        const SizedBox(height: KdTokens.s8),
        OutlinedButton(onPressed: () => Navigator.pop(context), child: Text(l.actionCancel)),
      ],
    );
  }
}

/// Warning shown when the identity key of the device changed. Pops with
/// `true` only after the user ticked the confirmation box and pressed
/// "Connect anyway".
class PeerKeyChangedSheet extends StatefulWidget {
  const PeerKeyChangedSheet({super.key, required this.info});

  final ConnectErrorInfo info;

  @override
  State<PeerKeyChangedSheet> createState() => _PeerKeyChangedSheetState();
}

class _PeerKeyChangedSheetState extends State<PeerKeyChangedSheet> {
  bool _confirmed = false;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final info = widget.info;
    return _SheetContent(
      children: [
        _SheetHeader(icon: info.icon, tone: KdTone.danger, title: info.title),
        const SizedBox(height: KdTokens.s16),
        KdBanner(tone: KdTone.danger, title: info.body, message: info.hint),
        const SizedBox(height: KdTokens.s12),
        InkWell(
          key: const ValueKey('key-confirm'),
          borderRadius: BorderRadius.circular(KdTokens.rControl),
          onTap: () => setState(() => _confirmed = !_confirmed),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: kdMinTouchTarget),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Checkbox(
                  value: _confirmed,
                  onChanged: (v) => setState(() => _confirmed = v ?? false),
                ),
                const SizedBox(width: KdTokens.s4),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: KdTokens.s8),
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
        const SizedBox(height: KdTokens.s16),
        FilledButton(onPressed: () => Navigator.pop(context, false), child: Text(l.actionCancel)),
        const SizedBox(height: KdTokens.s8),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: t.danger,
            foregroundColor: scheme.onError,
            disabledBackgroundColor: t.surfaceSunken,
            disabledForegroundColor: t.textTertiary,
          ),
          onPressed: _confirmed ? () => Navigator.pop(context, true) : null,
          child: Text(l.connectPeerKeyChangedAnyway),
        ),
      ],
    );
  }
}
