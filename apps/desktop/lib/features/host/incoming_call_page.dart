import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/second_clock.dart';
import '../home/home_styles.dart';
import '../voice/voice_actions.dart';
import '../voice/voice_live.dart';
import '../voice/voice_widgets.dart';

/// Content of the small window that rings when the controller of this computer
/// calls: who calls, and Answer or Decline.
///
/// The window goes away by itself once the call is not ringing any more: it was
/// answered or declined, the caller hung up, the time ran out, voice was
/// switched off or the session ended. Decline (and Escape) refuse it; the
/// countdown only counts down to the moment the core gives up on the call, and
/// does not refuse anything by itself.
///
/// The microphone is sorted out before the call is answered, in this window: the
/// first time it says why the microphone is needed, and a refused microphone
/// leads to the system settings. Until then the call keeps ringing.
class IncomingCallPage extends StatefulWidget {
  const IncomingCallPage({
    super.key,
    required this.live,
    required this.callerName,
    required this.callerId,
    required this.onClose,
  });

  final VoiceLive live;
  final String callerName;
  final String callerId;

  /// Closes the window; the window host decides what that means.
  final VoidCallback onClose;

  @override
  State<IncomingCallPage> createState() => _IncomingCallPageState();
}

class _IncomingCallPageState extends State<IncomingCallPage> {
  Timer? _timer;
  bool _closing = false;
  late int _left;

  @override
  void initState() {
    super.initState();
    _left = widget.live.ringSecondsLeft(SecondClock.currentTime());
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
    widget.live.addListener(_onLive);
  }

  @override
  void dispose() {
    widget.live.removeListener(_onLive);
    _timer?.cancel();
    super.dispose();
  }

  void _tick() {
    if (!mounted) return;
    final left = widget.live.ringSecondsLeft(SecondClock.currentTime());
    setState(() => _left = left);
    if (left <= 0) _close();
  }

  void _onLive() {
    if (!widget.live.ringingIn) {
      _close();
    } else if (mounted) {
      // The microphone question comes and goes in the middle of the window.
      setState(() {});
    }
  }

  void _close() {
    if (_closing) return;
    _closing = true;
    _timer?.cancel();
    widget.onClose();
  }

  Future<void> _answer() async {
    if (_closing) return;
    if (await answerVoiceCall(context, widget.live)) _close();
  }

  Future<void> _decline() async {
    if (_closing) return;
    // The window goes away at once; a refusal that takes a moment must not leave
    // a ringing window behind.
    final live = widget.live;
    final refused = runVoiceAction(context, live, live.reject);
    _close();
    await refused;
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final urgent = _left > 0 && _left <= 10;
    final guided = widget.live.guide != null;
    final progress = (_left / VoiceLive.ringDuration.inSeconds).clamp(0.0, 1.0);
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): _decline},
      child: Scaffold(
        backgroundColor: t.canvas,
        body: Column(
          children: [
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(
                    horizontal: KdTokens.s24,
                    vertical: KdTokens.s16,
                  ),
                  child: guided
                      ? VoiceCallBody(live: widget.live, peerName: widget.callerName)
                      : Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 60,
                              height: 60,
                              decoration: BoxDecoration(
                                color: t.accentSoft,
                                shape: BoxShape.circle,
                              ),
                              child: Icon(Icons.ring_volume_rounded, size: 30, color: t.accent),
                            ),
                            const SizedBox(height: KdTokens.s16),
                            Text(
                              l.voiceIncoming(widget.callerName),
                              key: const ValueKey('incoming-call-headline'),
                              textAlign: TextAlign.center,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: text.titleLarge!.copyWith(fontSize: 19),
                            ),
                            if (widget.callerId.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                widget.callerId,
                                textAlign: TextAlign.center,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: monoStyle(
                                  context,
                                  size: 12.5,
                                  weight: FontWeight.w400,
                                  color: t.textTertiary,
                                ),
                              ),
                            ],
                            const SizedBox(height: KdTokens.s12),
                            Text(
                              l.voiceIncomingHint,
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
                      Flexible(
                        child: Text(
                          l.voiceIncomingCountdown(_left),
                          key: const ValueKey('incoming-call-countdown'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodySmall!.copyWith(
                            color: urgent ? t.warning : t.textSecondary,
                            fontWeight: urgent ? FontWeight.w600 : FontWeight.w400,
                          ),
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
                          key: const ValueKey('incoming-call-decline'),
                          autofocus: true,
                          style: OutlinedButton.styleFrom(minimumSize: const Size(0, 46)),
                          onPressed: _decline,
                          child: Text(l.voiceDecline),
                        ),
                      ),
                      const SizedBox(width: KdTokens.s12),
                      Expanded(
                        child: FilledButton(
                          key: const ValueKey('incoming-call-answer'),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, 46),
                            backgroundColor: t.success,
                            foregroundColor: t.isDark ? const Color(0xFF06241A) : Colors.white,
                          ),
                          onPressed: _answer,
                          child: Text(l.voiceAnswer),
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
