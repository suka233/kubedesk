import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import 'host_request_widgets.dart';

/// Content of the confirmation window for a request for administrator access,
/// which a controller makes of a Windows computer that runs without being
/// installed.
///
/// "Allow" and "Reject" (and Escape) answer through [onAnswer] and then call
/// [onClose]; the window host decides what closing means. The countdown runs
/// down to the moment the request lapses; at zero it is refused, as an
/// unanswered request is. Only the first answer counts.
///
/// Allowing does not give anything yet: Windows then asks for its own
/// confirmation (UAC), and the page says so.
class ElevationRequestPage extends StatefulWidget {
  const ElevationRequestPage({
    super.key,
    required this.request,
    required this.onAnswer,
    required this.onClose,
    this.now = DateTime.now,
  });

  final ElevationRequest request;

  /// Delivers the decision to the core.
  final Future<void> Function(bool allow) onAnswer;
  final VoidCallback onClose;

  /// Clock for the countdown; tests inject their own.
  final DateTime Function() now;

  @override
  State<ElevationRequestPage> createState() => _ElevationRequestPageState();
}

class _ElevationRequestPageState extends State<ElevationRequestPage> {
  late final Duration _total;
  Timer? _timer;
  bool _decided = false;
  late int _remaining;

  @override
  void initState() {
    super.initState();
    final left = widget.request.expiresAt.difference(widget.now());
    _total = left > const Duration(seconds: 1) ? left : const Duration(seconds: 1);
    _remaining = _secondsLeft();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  int _secondsLeft() {
    final ms = widget.request.expiresAt.difference(widget.now()).inMilliseconds;
    return ms <= 0 ? 0 : (ms / 1000).ceil();
  }

  void _tick() {
    if (!mounted) return;
    final left = _secondsLeft();
    setState(() => _remaining = left);
    if (left <= 0) unawaited(_decide(allow: false));
  }

  Future<void> _decide({required bool allow}) async {
    if (_decided) return;
    setState(() => _decided = true);
    _timer?.cancel();
    // The window goes away at once; what Windows asks next is asked elsewhere,
    // and an answer that takes a while must not leave a dead window behind.
    final answered = widget.onAnswer(allow);
    widget.onClose();
    await answered;
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final r = widget.request;
    final urgent = _remaining <= 10;
    final progress = (_remaining * 1000 / _total.inMilliseconds).clamp(0.0, 1.0);

    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => _decide(allow: false)},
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
                          child: Icon(
                            Icons.admin_panel_settings_rounded,
                            color: t.warning,
                            size: 24,
                          ),
                        ),
                        const SizedBox(width: KdTokens.s16),
                        Expanded(
                          child: Text(
                            l.hostElevateHeadline(
                              deviceDisplayName(l, name: r.peerName, id: r.peerId),
                            ),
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
                            label: l.hostFieldId,
                            child: HostRequestMono(r.peerId),
                          ),
                          const SizedBox(height: 10),
                          HostRequestField(
                            label: l.hostFieldFingerprint,
                            child: HostRequestFingerprint(r.fingerprint),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: KdTokens.s16),
                    Text(l.hostElevateIntro, style: text.bodyMedium),
                    const SizedBox(height: KdTokens.s12),
                    _Point(icon: Icons.shield_outlined, text: l.hostElevateStepUac),
                    const SizedBox(height: KdTokens.s12),
                    _Point(
                      icon: Icons.lock_open_rounded,
                      text: l.hostElevateStepScope,
                      warn: true,
                    ),
                    const SizedBox(height: KdTokens.s12),
                    _Point(icon: Icons.restore_rounded, text: l.hostElevateStepRestore),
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
                  Row(
                    children: [
                      Icon(
                        Icons.timer_outlined,
                        size: 15,
                        color: urgent ? t.warning : t.textTertiary,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        l.hostCountdown(_remaining),
                        key: const ValueKey('elevation-countdown'),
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
                          key: const ValueKey('elevation-reject'),
                          autofocus: true,
                          style: OutlinedButton.styleFrom(minimumSize: const Size(0, 46)),
                          onPressed: _decided ? null : () => _decide(allow: false),
                          child: Text(l.hostReject),
                        ),
                      ),
                      const SizedBox(width: KdTokens.s12),
                      Expanded(
                        child: FilledButton(
                          key: const ValueKey('elevation-allow'),
                          style: FilledButton.styleFrom(minimumSize: const Size(0, 46)),
                          onPressed: _decided ? null : () => _decide(allow: true),
                          child: Text(l.hostAllow),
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
    );
  }
}

/// One thing the person here should know before allowing: an icon, and a line.
/// A [warn] point is about what the other side will be able to do.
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
