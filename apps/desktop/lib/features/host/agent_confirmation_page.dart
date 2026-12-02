import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../home/home_styles.dart';
import '../home/relative_time.dart';

/// Content of the confirmation window for one agent action.
///
/// "Allow" and "Deny" (and Escape) answer through [onAnswer] and then call
/// [onClose]; the window host decides what closing means. Only the first
/// answer counts.
///
/// With [AgentConfirmation.expiresAt] the page counts down to the moment the
/// core refuses the action by itself. At zero it only says so: nothing is
/// answered, the core has already decided, and the window host closes the page
/// when the core announces it.
class AgentConfirmationPage extends StatefulWidget {
  const AgentConfirmationPage({
    super.key,
    required this.confirmation,
    required this.onAnswer,
    required this.onClose,
    this.now = DateTime.now,
  });

  final AgentConfirmation confirmation;

  /// Delivers the decision to the core.
  final Future<void> Function(bool allow) onAnswer;
  final VoidCallback onClose;

  /// Clock for the "requested" time and the countdown; tests inject their own.
  final DateTime Function() now;

  @override
  State<AgentConfirmationPage> createState() => _AgentConfirmationPageState();
}

class _AgentConfirmationPageState extends State<AgentConfirmationPage> {
  bool _decided = false;
  Timer? _timer;
  // Takes the keyboard when the buttons go away, so that Escape still closes.
  final FocusNode _pageFocus = FocusNode(debugLabel: 'agent-confirmation');
  late Duration _total;
  int _remaining = 0;

  DateTime? get _expiresAt => widget.confirmation.expiresAt;
  bool get _expired => _expiresAt != null && _remaining <= 0;

  @override
  void initState() {
    super.initState();
    final end = _expiresAt;
    if (end == null) return;
    // The bar shows how much of the whole waiting time is left.
    final whole = end.difference(widget.confirmation.requestedAt);
    final left = end.difference(widget.now());
    _total = whole > Duration.zero ? whole : left;
    if (_total < const Duration(seconds: 1)) _total = const Duration(seconds: 1);
    _remaining = _secondsLeft(end);
    if (_remaining > 0) _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _pageFocus.dispose();
    super.dispose();
  }

  int _secondsLeft(DateTime end) {
    final ms = end.difference(widget.now()).inMilliseconds;
    return ms <= 0 ? 0 : (ms / 1000).ceil();
  }

  void _tick() {
    final end = _expiresAt;
    if (!mounted || end == null) return;
    final left = _secondsLeft(end);
    setState(() => _remaining = left);
    if (left <= 0) {
      _timer?.cancel();
      _pageFocus.requestFocus();
    }
  }

  Future<void> _decide(bool allow) async {
    if (_decided || _expired) return;
    setState(() => _decided = true);
    _timer?.cancel();
    await widget.onAnswer(allow);
    widget.onClose();
  }

  /// Escape: refuses; once the time is up there is nothing left to answer.
  void _escape() {
    if (_expired) {
      widget.onClose();
    } else {
      unawaited(_decide(false));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final c = widget.confirmation;
    final summary = c.summary.trim();
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): _escape},
      child: Focus(
        focusNode: _pageFocus,
        child: Scaffold(
          backgroundColor: t.canvas,
          body: Column(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(
                    KdTokens.s24,
                    KdTokens.s20,
                    KdTokens.s24,
                    KdTokens.s16,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 44,
                            height: 44,
                            decoration: BoxDecoration(
                              color: t.warningSoft,
                              borderRadius: BorderRadius.circular(KdTokens.rCard),
                            ),
                            child: Icon(Icons.smart_toy_outlined, color: t.warning, size: 24),
                          ),
                          const SizedBox(width: KdTokens.s16),
                          Expanded(
                            child: Text(
                              l.hostAgentHeadline(c.peerName),
                              style: text.titleLarge!.copyWith(fontSize: 19),
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: KdTokens.s16),
                      KdCard(
                        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: 14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _Label(l.hostAgentFieldAction),
                            const SizedBox(height: 6),
                            _MethodChip(c.method),
                            const SizedBox(height: KdTokens.s16),
                            _Label(l.hostAgentFieldDetails),
                            const SizedBox(height: 6),
                            _SummaryBox(
                              summary.isEmpty ? l.hostAgentNoDetails : summary,
                              summary.isEmpty,
                            ),
                            const SizedBox(height: KdTokens.s16),
                            _Label(l.hostAgentFieldRequested),
                            const SizedBox(height: 4),
                            Text(
                              relativeTime(l, c.requestedAt, widget.now()),
                              style: text.bodyMedium,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: KdTokens.s12),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 1),
                            child: Icon(Icons.warning_amber_rounded, size: 18, color: t.warning),
                          ),
                          const SizedBox(width: KdTokens.s8),
                          Expanded(
                            child: Text(
                              l.hostAgentWarning,
                              style: text.bodyMedium!.copyWith(color: t.textSecondary),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.fromLTRB(
                  KdTokens.s24,
                  14,
                  KdTokens.s24,
                  KdTokens.s16,
                ),
                decoration: BoxDecoration(
                  color: t.surface,
                  border: Border(top: BorderSide(color: t.outline)),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_expiresAt != null) ...[
                      _Countdown(remaining: _remaining, total: _total),
                      const SizedBox(height: KdTokens.s16),
                    ],
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            autofocus: true,
                            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 46)),
                            onPressed: _decided || _expired ? null : () => _decide(false),
                            child: Text(l.hostAgentDeny),
                          ),
                        ),
                        const SizedBox(width: KdTokens.s12),
                        Expanded(
                          child: FilledButton(
                            style: FilledButton.styleFrom(minimumSize: const Size(0, 46)),
                            onPressed: _decided || _expired ? null : () => _decide(true),
                            child: Text(l.hostAgentAllow),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "Refused automatically in 42 s" with a bar that runs down; the last ten
/// seconds are drawn in the danger colour, and zero says the request is gone.
class _Countdown extends StatelessWidget {
  const _Countdown({required this.remaining, required this.total});

  final int remaining;
  final Duration total;

  static const _urgentSeconds = 10;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final expired = remaining <= 0;
    final urgent = remaining <= _urgentSeconds;
    final color = urgent ? t.danger : t.textSecondary;
    final progress = (remaining * 1000 / total.inMilliseconds).clamp(0.0, 1.0);
    return Semantics(
      container: true,
      liveRegion: expired,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                expired ? Icons.timer_off_outlined : Icons.timer_outlined,
                size: 15,
                color: urgent ? t.danger : t.textTertiary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  expired ? l.hostAgentCountdownExpired : l.hostAgentCountdown(remaining),
                  style: text.bodySmall!.copyWith(
                    color: color,
                    fontWeight: urgent ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: KdTokens.s8),
          KdProgressBar(
            value: progress,
            tone: urgent ? KdTone.danger : KdTone.warning,
            height: 4,
          ),
        ],
      ),
    );
  }
}

class _Label extends StatelessWidget {
  const _Label(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Text(
    label.toUpperCase(),
    style: Theme.of(
      context,
    ).textTheme.labelSmall!.copyWith(color: context.kd.textTertiary, letterSpacing: 0.8),
  );
}

/// The structured method name, such as `files.upload`.
class _MethodChip extends StatelessWidget {
  const _MethodChip(this.method);

  final String method;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: t.accentSoft,
          borderRadius: BorderRadius.circular(KdTokens.rSmall),
        ),
        child: SelectableText(
          method,
          style: monoStyle(context, size: 13.5, weight: FontWeight.w600, color: t.accent),
        ),
      ),
    );
  }
}

/// The summary of the action, exactly as the agent gave it: selectable, in a
/// scrollable box of at most about eight lines.
class _SummaryBox extends StatefulWidget {
  const _SummaryBox(this.summary, this.placeholder);

  final String summary;
  final bool placeholder;

  @override
  State<_SummaryBox> createState() => _SummaryBoxState();
}

class _SummaryBoxState extends State<_SummaryBox> {
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    const size = 13.0;
    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(maxHeight: size * 1.5 * 8 + 20),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: t.surfaceSunken,
        borderRadius: BorderRadius.circular(KdTokens.rControl),
        border: Border.all(color: t.outline),
      ),
      child: Scrollbar(
        controller: _scroll,
        child: SingleChildScrollView(
          controller: _scroll,
          child: widget.placeholder
              ? Text(
                  widget.summary,
                  style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: t.textTertiary),
                )
              : SelectableText(
                  widget.summary,
                  style: monoStyle(
                    context,
                    size: size,
                    weight: FontWeight.w400,
                  ).copyWith(height: 1.5),
                ),
        ),
      ),
    );
  }
}
