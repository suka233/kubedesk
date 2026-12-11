import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../brand.dart';
import '../../l10n/l10n.dart';
import '../home/home_styles.dart';
import 'connect_dialogs.dart';
import 'connect_errors.dart';

/// The frame of every step that asks something of the user in a tab that is
/// connecting: an icon, what it is about, what to read or fill in, and the
/// buttons. It floats over the same ground as the loading screen, so the steps
/// look like part of the connection and not like a window put on top of it.
class ConnectCardFrame extends StatelessWidget {
  const ConnectCardFrame({
    super.key,
    required this.title,
    required this.icon,
    required this.tone,
    this.body,
    this.content = const [],
    this.actions = const [],
    this.maxWidth = 460,
  });

  final String title;
  final IconData icon;
  final KdTone tone;

  /// The sentence under the title.
  final String? body;

  /// What the card shows between the sentence and the buttons.
  final List<Widget> content;

  /// Buttons, the least important first: the last one is the main one and sits
  /// at the end of the row.
  final List<Widget> actions;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: SizedBox(
          width: double.infinity,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: t.surfaceRaised.withValues(alpha: t.isDark ? 0.88 : 0.94),
              borderRadius: BorderRadius.circular(KdTokens.rDialog),
              border: Border.all(color: t.outline),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: t.isDark ? 0.35 : 0.07),
                  blurRadius: 32,
                  offset: const Offset(0, 12),
                ),
              ],
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                KdTokens.s24,
                KdTokens.s24,
                KdTokens.s24,
                KdTokens.s20,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: tone.background(t),
                          borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
                        ),
                        child: Icon(icon, size: 22, color: tone.foreground(t)),
                      ),
                      const SizedBox(width: KdTokens.s16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Semantics(
                              header: true,
                              child: Text(
                                title,
                                style: text.titleLarge!.copyWith(color: t.textPrimary),
                              ),
                            ),
                            if (body != null) ...[
                              const SizedBox(height: KdTokens.s4),
                              Text(
                                body!,
                                style: text.bodyMedium!.copyWith(color: t.textSecondary),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                  for (final part in content) ...[const SizedBox(height: KdTokens.s16), part],
                  if (actions.isNotEmpty) ...[
                    const SizedBox(height: KdTokens.s20),
                    SizedBox(
                      width: double.infinity,
                      child: Wrap(
                        alignment: WrapAlignment.end,
                        spacing: KdTokens.s8,
                        runSpacing: KdTokens.s8,
                        children: actions,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A short remark on a quiet ground: why something is asked, what to do next,
/// or something to know about the attempt.
class ConnectNote extends StatelessWidget {
  const ConnectNote({
    super.key,
    required this.text,
    this.icon = Icons.info_outline_rounded,
    this.tone = KdTone.neutral,
  });

  final String text;
  final IconData icon;
  final KdTone tone;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final style = Theme.of(context).textTheme.bodyMedium!;
    final quiet = tone == KdTone.neutral;
    final fg = tone.foreground(t);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tone.background(t),
        borderRadius: BorderRadius.circular(KdTokens.rControl),
        border: quiet ? null : Border.all(color: fg.withValues(alpha: 0.28)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: KdTokens.s12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(icon, size: 18, color: quiet ? t.textTertiary : fg),
            ),
            const SizedBox(width: KdTokens.s12),
            Expanded(
              child: Text(
                text,
                style: style.copyWith(color: quiet ? t.textSecondary : t.textPrimary),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A box with a check mark and some lines of text; the whole row can be hit.
class _CheckRow extends StatelessWidget {
  const _CheckRow({super.key, required this.value, required this.onChanged, required this.lines});

  final bool value;
  final ValueChanged<bool> onChanged;
  final List<Widget> lines;

  @override
  Widget build(BuildContext context) => InkWell(
    borderRadius: BorderRadius.circular(KdTokens.rControl),
    onTap: () => onChanged(!value),
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: KdTokens.s8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // The box lines up with the left edge of the field above it.
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: SizedBox.square(
              dimension: 20,
              child: Checkbox(
                value: value,
                onChanged: (v) => onChanged(v ?? false),
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: lines),
          ),
        ],
      ),
    ),
  );
}

/// Asks for the password of the device, in the tab. Answers with the entered
/// [PasswordEntry], or null for "Cancel".
///
/// The field has the focus from the start and Enter sends it. After a refused
/// password the card shakes once and says so next to the field.
class ConnectPasswordCard extends StatefulWidget {
  const ConnectPasswordCard({
    super.key,
    required this.peerName,
    required this.wasWrong,
    required this.onAnswer,
    this.canRemember = false,
    this.notice,
  });

  final String peerName;

  /// A password was tried already and refused.
  final bool wasWrong;

  /// Offers to remember the password on this device.
  final bool canRemember;

  /// Something to know before typing, e.g. that a saved password stopped working.
  final String? notice;
  final ValueChanged<PasswordEntry?> onAnswer;

  @override
  State<ConnectPasswordCard> createState() => _ConnectPasswordCardState();
}

class _ConnectPasswordCardState extends State<ConnectPasswordCard>
    with SingleTickerProviderStateMixin {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focus = FocusNode();
  late final AnimationController _shake = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );
  bool _obscure = true;
  bool _remember = false;

  @override
  void initState() {
    super.initState();
    // The card may come while the button of the screen before it still has the
    // focus, and a field only takes it by itself when nothing else has it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.wasWrong && !_shake.isAnimating && _shake.value == 0) {
      if (!MediaQuery.disableAnimationsOf(context)) _shake.forward();
    }
  }

  @override
  void dispose() {
    _shake.dispose();
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (_controller.text.isEmpty) {
      _focus.requestFocus();
      return;
    }
    widget.onAnswer((password: _controller.text, remember: _remember));
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final wrong = widget.wasWrong;
    final info = describeConnectError(
      l,
      const KdError(KdErrorCode.wrongPassword),
      peerId: widget.peerName,
      passwordSupplied: wrong,
    );
    return AnimatedBuilder(
      animation: _shake,
      builder: (context, child) => Transform.translate(
        // A short swing to either side that dies away, like a head shaken "no".
        offset: Offset(math.sin(_shake.value * math.pi * 5) * 9 * (1 - _shake.value), 0),
        child: child,
      ),
      child: ConnectCardFrame(
        title: info.title,
        icon: wrong ? Icons.lock_reset_rounded : Icons.lock_outline_rounded,
        tone: wrong ? KdTone.warning : KdTone.accent,
        body: wrong ? l.connectTabPasswordRetry : l.connectTabPasswordWhy(widget.peerName),
        content: [
          if (widget.notice != null) ConnectNote(text: widget.notice!, tone: KdTone.warning),
          TextField(
            key: const ValueKey('connect-password-field'),
            controller: _controller,
            focusNode: _focus,
            autofocus: true,
            obscureText: _obscure,
            enableSuggestions: false,
            autocorrect: false,
            textInputAction: TextInputAction.go,
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              labelText: l.connectPasswordLabel,
              helperText: info.hint,
              helperMaxLines: 2,
              errorText: wrong ? l.connectPasswordRejected : null,
              errorMaxLines: 2,
              suffixIcon: KdIconButton(
                icon: _obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                tooltip: _obscure ? l.connectPasswordShow : l.connectPasswordHide,
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ),
          ),
          if (widget.canRemember)
            _CheckRow(
              key: const ValueKey('remember-password'),
              value: _remember,
              onChanged: (v) => setState(() => _remember = v),
              lines: [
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
        ],
        actions: [
          OutlinedButton(onPressed: () => widget.onAnswer(null), child: Text(l.actionCancel)),
          ListenableBuilder(
            listenable: _controller,
            builder: (context, _) => FilledButton(
              onPressed: _controller.text.isEmpty ? null : _submit,
              child: Text(l.homeConnectButton),
            ),
          ),
        ],
      ),
    );
  }
}

/// Warns that the device has a different identity key than the last time.
/// Answers `true` only after the box was ticked and "Connect anyway" pressed;
/// the way out ("Cancel") is the main button and has the focus.
class ConnectKeyChangedCard extends StatefulWidget {
  const ConnectKeyChangedCard({super.key, required this.peerName, required this.onAnswer});

  final String peerName;
  final ValueChanged<bool?> onAnswer;

  @override
  State<ConnectKeyChangedCard> createState() => _ConnectKeyChangedCardState();
}

class _ConnectKeyChangedCardState extends State<ConnectKeyChangedCard> {
  bool _confirmed = false;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final product = Brand.productName;
    Widget reason(IconData icon, Color color, String message) => Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(icon, size: 16, color: color),
        ),
        const SizedBox(width: KdTokens.s8),
        Expanded(
          child: Text(message, style: text.bodyMedium!.copyWith(color: t.textPrimary)),
        ),
      ],
    );
    return ConnectCardFrame(
      title: l.connectPeerKeyChangedTitle,
      icon: Icons.gpp_maybe_rounded,
      tone: KdTone.danger,
      maxWidth: 500,
      body: l.connectTabKeyWhat(product, widget.peerName),
      content: [
        DecoratedBox(
          decoration: BoxDecoration(
            color: t.surfaceSunken,
            borderRadius: BorderRadius.circular(KdTokens.rControl),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l.connectTabKeyReasonsTitle,
                  style: text.labelMedium!.copyWith(color: t.textSecondary),
                ),
                const SizedBox(height: KdTokens.s8),
                reason(
                  Icons.info_outline_rounded,
                  t.textTertiary,
                  l.connectTabKeyReasonCommon(product),
                ),
                const SizedBox(height: KdTokens.s8),
                reason(Icons.warning_amber_rounded, t.danger, l.connectTabKeyReasonDanger),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Divider(height: 1, thickness: 1, color: t.outline),
                ),
                Text(
                  l.connectTabKeyHowTitle,
                  style: text.labelMedium!.copyWith(color: t.textSecondary),
                ),
                const SizedBox(height: KdTokens.s4),
                Text(
                  l.connectTabKeyHow,
                  style: text.bodyMedium!.copyWith(color: t.textPrimary),
                ),
              ],
            ),
          ),
        ),
        _CheckRow(
          key: const ValueKey('confirm-new-identity'),
          value: _confirmed,
          onChanged: (v) => setState(() => _confirmed = v),
          lines: [
            Text(
              l.connectPeerKeyChangedConfirm,
              style: text.bodyMedium!.copyWith(color: t.textPrimary),
            ),
          ],
        ),
      ],
      actions: [
        OutlinedButton(
          style: ButtonStyle(
            foregroundColor: WidgetStateProperty.resolveWith(
              (s) => s.contains(WidgetState.disabled) ? t.textTertiary : t.danger,
            ),
            side: WidgetStateProperty.resolveWith(
              (s) => BorderSide(
                color: s.contains(WidgetState.disabled)
                    ? t.outline
                    : t.danger.withValues(alpha: 0.7),
              ),
            ),
            overlayColor: WidgetStateProperty.resolveWith((s) {
              if (s.contains(WidgetState.pressed)) return t.danger.withValues(alpha: 0.16);
              if (s.contains(WidgetState.hovered)) return t.danger.withValues(alpha: 0.08);
              return null;
            }),
          ),
          onPressed: _confirmed ? () => widget.onAnswer(true) : null,
          child: Text(l.connectPeerKeyChangedAnyway),
        ),
        FilledButton(
          autofocus: true,
          onPressed: () => widget.onAnswer(false),
          child: Text(l.actionCancel),
        ),
      ],
    );
  }
}

/// Explains a failed attempt in plain words and offers the next step. The
/// technical side (code, reason and message of the core) is folded away.
class ConnectErrorCard extends StatefulWidget {
  const ConnectErrorCard({
    super.key,
    required this.info,
    required this.onAction,
    this.retryEnabled = true,
  });

  final ConnectErrorInfo info;
  final ValueChanged<ConnectErrorAction> onAction;

  /// False while another connection is being made.
  final bool retryEnabled;

  @override
  State<ConnectErrorCard> createState() => _ConnectErrorCardState();
}

class _ConnectErrorCardState extends State<ConnectErrorCard> {
  bool _showDetails = false;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final info = widget.info;
    final isServerKey = info.code == KdErrorCode.serverKeyMismatch;
    final isServerDown = info.code == KdErrorCode.serverUnavailable;
    final onlyWayOut = !info.retryable && !isServerKey;
    return ConnectCardFrame(
      title: info.title,
      icon: info.icon,
      tone: info.tone,
      maxWidth: 480,
      body: info.body,
      content: [
        isServerKey
            ? ConnectNote(icon: Icons.gpp_bad_rounded, tone: KdTone.danger, text: info.hint)
            : ConnectNote(icon: Icons.lightbulb_outline_rounded, text: info.hint),
        // The server is the one thing the user can change when it cannot be reached.
        if (isServerDown)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('connect-error-server-settings'),
              style: TextButton.styleFrom(padding: const EdgeInsets.only(right: KdTokens.s12)),
              onPressed: () => widget.onAction(ConnectErrorAction.openSettings),
              icon: const Icon(Icons.dns_outlined, size: 18),
              label: Text(l.homeServerSettings),
            ),
          ),
        _ErrorDetails(
          info: info,
          open: _showDetails,
          onToggle: () => setState(() => _showDetails = !_showDetails),
        ),
      ],
      actions: [
        if (onlyWayOut)
          FilledButton(
            autofocus: true,
            onPressed: () => widget.onAction(ConnectErrorAction.close),
            child: Text(l.connectTabCloseTab),
          )
        else
          OutlinedButton(
            onPressed: () => widget.onAction(ConnectErrorAction.close),
            child: Text(l.connectTabCloseTab),
          ),
        if (isServerKey)
          FilledButton(
            autofocus: true,
            onPressed: () => widget.onAction(ConnectErrorAction.openSettings),
            child: Text(l.connectOpenServerSettings),
          ),
        if (info.retryable)
          FilledButton(
            autofocus: true,
            onPressed: widget.retryEnabled ? () => widget.onAction(ConnectErrorAction.retry) : null,
            child: Text(l.actionRetry),
          ),
      ],
    );
  }
}

/// "Technical details", folded away until asked for.
class _ErrorDetails extends StatelessWidget {
  const _ErrorDetails({required this.info, required this.open, required this.onToggle});

  final ConnectErrorInfo info;
  final bool open;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final lines = [
      (l.connectTabDetailCode, info.code),
      if (info.reasonCode case final reason? when reason.isNotEmpty)
        (l.connectTabDetailReason, reason),
      if (info.message.isNotEmpty) (l.connectTabDetailMessage, info.message),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        TextButton.icon(
          key: const ValueKey('connect-error-details'),
          onPressed: onToggle,
          style: TextButton.styleFrom(
            foregroundColor: t.textSecondary,
            padding: const EdgeInsets.only(right: KdTokens.s12),
            minimumSize: const Size(0, KdTokens.compactControlHeight),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          icon: AnimatedRotation(
            turns: open ? 0.25 : 0,
            duration: KdTokens.medium,
            curve: KdTokens.curve,
            child: const Icon(Icons.chevron_right_rounded, size: 20),
          ),
          label: Text(l.connectTabDetails),
        ),
        AnimatedSize(
          duration: KdTokens.medium,
          curve: KdTokens.curve,
          alignment: Alignment.topCenter,
          child: !open
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: const EdgeInsets.only(top: KdTokens.s8),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: t.surfaceSunken,
                      borderRadius: BorderRadius.circular(KdTokens.rControl),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 12, 6, 6),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                for (final (label, value) in lines)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: KdTokens.s8),
                                    child: Row(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        SizedBox(
                                          width: 76,
                                          child: Text(
                                            label,
                                            style: text.bodySmall!.copyWith(
                                              color: t.textTertiary,
                                            ),
                                          ),
                                        ),
                                        Expanded(
                                          child: SelectableText(
                                            value,
                                            style: monoStyle(
                                              context,
                                              size: 12,
                                              weight: FontWeight.w500,
                                              color: t.textPrimary,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                Padding(
                                  padding: const EdgeInsets.only(bottom: KdTokens.s8),
                                  child: Text(
                                    l.connectTabDetailsHint,
                                    style: text.bodySmall!.copyWith(color: t.textTertiary),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          KdCopyButton(
                            text: () =>
                                [for (final (label, value) in lines) '$label: $value'].join('\n'),
                            tooltip: l.connectTabDetailCopy,
                            copiedTooltip: l.actionCopied,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}

/// A security code as it is easiest to read and compare: six digits in two
/// groups of three. Anything else is shown as it came.
String formatSas(String sas) {
  final code = sas.trim();
  return RegExp(r'^\d{6}$').hasMatch(code) ? '${code.substring(0, 3)} ${code.substring(3)}' : code;
}

/// The security code of the connection, to compare with the one the other
/// computer shows in its approval window. Shown while waiting for it to accept.
class ConnectSasPanel extends StatelessWidget {
  const ConnectSasPanel({super.key, required this.sas, required this.peerName});

  final String sas;
  final String peerName;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final spoken = sas.replaceAll(RegExp(r'\s'), '').split('').join(' ');
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: SizedBox(
          width: double.infinity,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: t.accentSoft.withValues(alpha: t.isDark ? 0.85 : 0.9),
              borderRadius: BorderRadius.circular(KdTokens.rCard),
              border: Border.all(color: t.accent.withValues(alpha: 0.28)),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                KdTokens.s20,
                KdTokens.s16,
                KdTokens.s20,
                KdTokens.s16,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.verified_user_outlined, size: 16, color: t.accent),
                      const SizedBox(width: KdTokens.s8),
                      Flexible(
                        child: Text(
                          l.connectTabSasTitle,
                          style: text.labelLarge!.copyWith(color: t.accent),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: KdTokens.s8),
                  Semantics(
                    label: '${l.sessionInfoSas}: $spoken',
                    child: ExcludeSemantics(
                      child: SelectionArea(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            formatSas(sas),
                            maxLines: 1,
                            softWrap: false,
                            style: monoStyle(
                              context,
                              size: 36,
                              weight: FontWeight.w700,
                              color: t.textPrimary,
                              letterSpacing: 7,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: KdTokens.s8),
                  Text(
                    l.connectTabSasHint(peerName),
                    textAlign: TextAlign.center,
                    style: text.bodySmall!.copyWith(color: t.textSecondary),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
