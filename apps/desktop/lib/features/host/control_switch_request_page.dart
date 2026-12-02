import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import 'host_request_widgets.dart';

/// Where a request to take over control stands in its window.
enum ControlSwitchStage {
  /// Waiting for the person here to answer.
  asking,

  /// Agreed; the connection to the other computer is being set up.
  connecting,

  /// It did not work out; the old connection is as it was.
  failed,
}

/// One request from the controller of this computer to swap who controls whom,
/// as its window follows it. The coordinator moves it along as the core reports.
class ControlSwitchPrompt extends ChangeNotifier {
  ControlSwitchPrompt(this.request);

  /// The `incoming` event that started it.
  final ControlSwitchEvent request;

  ControlSwitchStage _stage = ControlSwitchStage.asking;
  ControlSwitchReason? _failure;

  ControlSwitchStage get stage => _stage;
  ControlSwitchReason? get failure => _failure;

  String get peerName => request.peerName ?? '';
  String get peerId => request.peerId ?? '';

  /// The moment the request lapses; half a minute from now when the core did not
  /// say.
  DateTime get expiresAt => request.expiresAt ?? DateTime.now().add(const Duration(seconds: 30));

  void connecting() {
    if (_stage != ControlSwitchStage.asking) return;
    _stage = ControlSwitchStage.connecting;
    notifyListeners();
  }

  void failed(ControlSwitchReason? reason) {
    _stage = ControlSwitchStage.failed;
    _failure = reason ?? ControlSwitchReason.connectionFailed;
    notifyListeners();
  }
}

/// Content of the confirmation window for a request to swap who controls whom:
/// the controller asks to be controlled in turn, so the person here is asked
/// whether they will take control of that computer.
///
/// "Agree" and "Reject" (and Escape) answer through [onAnswer]. Rejecting closes
/// the window at once. Agreeing keeps it, saying that the connection is being
/// set up, until the new session opens (the coordinator then closes it) or it
/// fails (the window then says so and offers Close); this computer stays
/// connected as it was meanwhile. The countdown runs down to the moment the
/// request lapses; at zero it is refused, as an unanswered one is.
class ControlSwitchRequestPage extends StatefulWidget {
  const ControlSwitchRequestPage({
    super.key,
    required this.prompt,
    required this.onAnswer,
    required this.onClose,
    this.now = DateTime.now,
  });

  final ControlSwitchPrompt prompt;

  /// Delivers the decision to the core; throws the bridge's error when the core
  /// cannot take it any more.
  final Future<void> Function(bool allow) onAnswer;
  final VoidCallback onClose;

  /// Clock for the countdown; tests inject their own.
  final DateTime Function() now;

  @override
  State<ControlSwitchRequestPage> createState() => _ControlSwitchRequestPageState();
}

class _ControlSwitchRequestPageState extends State<ControlSwitchRequestPage> {
  late final Duration _total;
  Timer? _timer;
  bool _answered = false;
  late int _remaining;

  ControlSwitchPrompt get _prompt => widget.prompt;

  @override
  void initState() {
    super.initState();
    final left = _prompt.expiresAt.difference(widget.now());
    _total = left > const Duration(seconds: 1) ? left : const Duration(seconds: 1);
    _remaining = _secondsLeft();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
    _prompt.addListener(_onPrompt);
  }

  @override
  void dispose() {
    _prompt.removeListener(_onPrompt);
    _timer?.cancel();
    super.dispose();
  }

  int _secondsLeft() {
    final ms = _prompt.expiresAt.difference(widget.now()).inMilliseconds;
    return ms <= 0 ? 0 : (ms / 1000).ceil();
  }

  void _onPrompt() {
    if (mounted) setState(() {});
  }

  void _tick() {
    if (!mounted || _prompt.stage != ControlSwitchStage.asking) return;
    final left = _secondsLeft();
    setState(() => _remaining = left);
    if (left <= 0) unawaited(_decide(allow: false));
  }

  Future<void> _decide({required bool allow}) async {
    if (_answered || _prompt.stage != ControlSwitchStage.asking) return;
    _answered = true;
    _timer?.cancel();
    if (!allow) {
      // Gone at once; an answer that takes a moment must not leave it behind.
      final answered = widget.onAnswer(false).catchError((Object _) {});
      widget.onClose();
      await answered;
      return;
    }
    _prompt.connecting();
    try {
      await widget.onAnswer(true);
    } on KdError catch (error) {
      // The request lapsed or the connection could not even be started.
      _prompt.failed(ControlSwitchReason.fromCode(error.code));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final body = switch (_prompt.stage) {
      ControlSwitchStage.asking => _asking(context),
      ControlSwitchStage.connecting => _connecting(context),
      ControlSwitchStage.failed => _failed(context),
    };
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_prompt.stage == ControlSwitchStage.asking) {
            unawaited(_decide(allow: false));
          } else if (_prompt.stage == ControlSwitchStage.failed) {
            widget.onClose();
          }
        },
      },
      child: Scaffold(backgroundColor: t.canvas, body: body),
    );
  }

  Widget _icon(BuildContext context, {required IconData icon, required KdTone tone}) {
    final t = context.kd;
    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: tone.background(t),
        borderRadius: BorderRadius.circular(KdTokens.rCard),
      ),
      child: Icon(icon, color: tone.foreground(t), size: 24),
    );
  }

  Widget _asking(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final urgent = _remaining <= 10;
    final progress = (_remaining * 1000 / _total.inMilliseconds).clamp(0.0, 1.0);
    final name = deviceDisplayName(l, name: _prompt.peerName, id: _prompt.peerId);
    return Column(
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
                    _icon(context, icon: Icons.sync_alt_rounded, tone: KdTone.accent),
                    const SizedBox(width: KdTokens.s16),
                    Expanded(
                      child: Text(
                        l.controlSwitchHeadline,
                        key: const ValueKey('control-switch-headline'),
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
                      HostRequestField(
                        label: l.controlSwitchFieldName,
                        child: Text(
                          name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: text.titleSmall,
                        ),
                      ),
                      if (_prompt.peerId.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        HostRequestField(
                          label: l.hostFieldId,
                          child: HostRequestMono(_prompt.peerId),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: KdTokens.s16),
                Text(l.controlSwitchIntro, style: text.bodyMedium),
                const SizedBox(height: KdTokens.s12),
                _Point(icon: Icons.desktop_windows_outlined, text: l.controlSwitchStepSee),
                const SizedBox(height: KdTokens.s12),
                _Point(icon: Icons.link_off_rounded, text: l.controlSwitchStepEnd, warn: true),
                const SizedBox(height: KdTokens.s12),
                _Point(icon: Icons.tune_rounded, text: l.controlSwitchStepMore),
              ],
            ),
          ),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(KdTokens.s24, 14, KdTokens.s24, KdTokens.s16),
          decoration: BoxDecoration(
            color: t.surface,
            border: Border(top: BorderSide(color: t.outline)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.timer_outlined, size: 15, color: urgent ? t.warning : t.textTertiary),
                  const SizedBox(width: 6),
                  Text(
                    l.hostCountdown(_remaining),
                    key: const ValueKey('control-switch-countdown'),
                    style: text.bodySmall!.copyWith(
                      color: urgent ? t.warning : t.textSecondary,
                      fontWeight: urgent ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: KdTokens.s8),
              KdProgressBar(
                value: progress,
                tone: urgent ? KdTone.warning : KdTone.accent,
                height: 4,
              ),
              const SizedBox(height: KdTokens.s16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      key: const ValueKey('control-switch-reject'),
                      autofocus: true,
                      style: OutlinedButton.styleFrom(minimumSize: const Size(0, 46)),
                      onPressed: _answered ? null : () => _decide(allow: false),
                      child: Text(l.hostReject),
                    ),
                  ),
                  const SizedBox(width: KdTokens.s12),
                  Expanded(
                    flex: 2,
                    child: FilledButton(
                      key: const ValueKey('control-switch-allow'),
                      style: FilledButton.styleFrom(minimumSize: const Size(0, 46)),
                      onPressed: _answered ? null : () => _decide(allow: true),
                      child: Text(l.controlSwitchAgree),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _connecting(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final name = deviceDisplayName(l, name: _prompt.peerName, id: _prompt.peerId);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(KdTokens.s24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 36,
              height: 36,
              child: CircularProgressIndicator(strokeWidth: 3, color: t.accent),
            ),
            const SizedBox(height: KdTokens.s20),
            Text(
              l.controlSwitchConnectingTitle(name),
              key: const ValueKey('control-switch-connecting'),
              textAlign: TextAlign.center,
              style: text.titleLarge!.copyWith(fontSize: 19),
            ),
            const SizedBox(height: KdTokens.s8),
            Text(
              l.controlSwitchConnectingBody,
              textAlign: TextAlign.center,
              style: text.bodyMedium!.copyWith(color: t.textSecondary),
            ),
          ],
        ),
      ),
    );
  }

  Widget _failed(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final reason = switch (_prompt.failure) {
      ControlSwitchReason.timedOut => l.controlSwitchFailedReasonTimeout,
      ControlSwitchReason.credentialExpired ||
      ControlSwitchReason.credentialRejected => l.controlSwitchFailedReasonCredential,
      ControlSwitchReason.connectionFailed => l.controlSwitchFailedReasonConnection,
      _ => l.controlSwitchFailedReasonOther,
    };
    return Column(
      children: [
        Expanded(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(KdTokens.s24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _icon(context, icon: Icons.error_outline_rounded, tone: KdTone.danger),
                  const SizedBox(height: KdTokens.s16),
                  Text(
                    l.controlSwitchFailedTitle,
                    key: const ValueKey('control-switch-failed'),
                    textAlign: TextAlign.center,
                    style: text.titleLarge!.copyWith(fontSize: 19),
                  ),
                  const SizedBox(height: KdTokens.s8),
                  Text(
                    reason,
                    textAlign: TextAlign.center,
                    style: text.bodyMedium,
                  ),
                  const SizedBox(height: KdTokens.s4),
                  Text(
                    l.controlSwitchFailedBody,
                    textAlign: TextAlign.center,
                    style: text.bodyMedium!.copyWith(color: t.textSecondary),
                  ),
                ],
              ),
            ),
          ),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(KdTokens.s24, 14, KdTokens.s24, KdTokens.s16),
          decoration: BoxDecoration(
            color: t.surface,
            border: Border(top: BorderSide(color: t.outline)),
          ),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton(
              key: const ValueKey('control-switch-close'),
              autofocus: true,
              style: FilledButton.styleFrom(minimumSize: const Size(0, 46)),
              onPressed: widget.onClose,
              child: Text(l.actionClose),
            ),
          ),
        ),
      ],
    );
  }
}

/// One thing the person here should know before agreeing: an icon, and a line.
/// A [warn] point is about what changes for them.
class _Point extends StatelessWidget {
  const _Point({required this.icon, required this.text, this.warn = false});

  final IconData icon;
  final String text;
  final bool warn;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            color: warn ? t.warningSoft : t.surfaceSunken,
            borderRadius: BorderRadius.circular(KdTokens.rSmall + 2),
          ),
          child: Icon(icon, size: 16, color: warn ? t.warning : t.textSecondary),
        ),
        const SizedBox(width: KdTokens.s12),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Text(
              text,
              style: Theme.of(
                context,
              ).textTheme.bodyMedium!.copyWith(color: warn ? t.textPrimary : t.textSecondary),
            ),
          ),
        ),
      ],
    );
  }
}
