import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../home/home_styles.dart';
import 'host_request_widgets.dart';

/// Content of the confirmation window for a device that wants to cast to this computer: who
/// it is, what it shows, whether the sound comes along, whether the picture may be operated,
/// and what allowing does to a cast that is showing already.
///
/// Allow and Decline (or the countdown running out) answer [request] and call [onClose]; the
/// window host decides what closing means. [offer] tells what the request is about.
class CastOfferPage extends StatefulWidget {
  const CastOfferPage({
    super.key,
    required this.request,
    required this.offer,
    required this.onClose,
    this.now = DateTime.now,
  });

  final IncomingRequest request;
  final CastOffer offer;
  final VoidCallback onClose;

  /// Clock used for the countdown; tests inject their own.
  final DateTime Function() now;

  @override
  State<CastOfferPage> createState() => _CastOfferPageState();
}

class _CastOfferPageState extends State<CastOfferPage> {
  late final Duration _total;
  Timer? _timer;
  bool _decided = false;
  late int _remaining;

  @override
  void initState() {
    super.initState();
    final left = widget.offer.expiresAt.difference(widget.now());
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
    final ms = widget.offer.expiresAt.difference(widget.now()).inMilliseconds;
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
    _decided = true;
    _timer?.cancel();
    if (allow) {
      await widget.request.approve({Permission.view});
    } else {
      await widget.request.reject();
    }
    widget.onClose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final offer = widget.offer;
    final urgent = _remaining <= 10;
    final progress = (_remaining * 1000 / _total.inMilliseconds).clamp(0.0, 1.0);
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => _decide(allow: false)},
      child: Focus(
        autofocus: true,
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
                      if (offer.firstContact) ...[
                        KdBanner(
                          key: const ValueKey('cast-offer-first-contact'),
                          tone: KdTone.warning,
                          title: l.castOfferFirstContact,
                        ),
                        const SizedBox(height: KdTokens.s16),
                      ],
                      Semantics(
                        header: true,
                        child: Row(
                          children: [
                            Container(
                              width: 44,
                              height: 44,
                              decoration: BoxDecoration(
                                color: t.accentSoft,
                                borderRadius: BorderRadius.circular(KdTokens.rCard),
                              ),
                              child: Icon(Icons.cast_connected_rounded, color: t.accent, size: 24),
                            ),
                            const SizedBox(width: KdTokens.s16),
                            Expanded(
                              child: Text(
                                l.castOfferHeadline(offer.fromName),
                                key: const ValueKey('cast-offer-headline'),
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: text.titleLarge!.copyWith(fontSize: 19),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: KdTokens.s16),
                      KdCard(
                        padding: const EdgeInsets.symmetric(
                          horizontal: KdTokens.s16,
                          vertical: KdTokens.s4,
                        ),
                        child: Column(
                          children: [
                            _Fact(
                              key: const ValueKey('cast-offer-source'),
                              icon: Icons.desktop_windows_outlined,
                              label: l.castOfferSource,
                              value: offer.sourceName,
                            ),
                            Divider(height: 1, color: t.outline),
                            _Fact(
                              key: const ValueKey('cast-offer-sound'),
                              icon: offer.withAudio
                                  ? Icons.volume_up_outlined
                                  : Icons.volume_off_outlined,
                              label: l.castOfferSound,
                              value: offer.withAudio ? l.castOfferSoundOn : l.castOfferSoundOff,
                            ),
                            Divider(height: 1, color: t.outline),
                            _Fact(
                              key: const ValueKey('cast-offer-control'),
                              icon: offer.allowControl
                                  ? Icons.touch_app_outlined
                                  : Icons.visibility_outlined,
                              label: l.castOfferControl,
                              value: offer.allowControl
                                  ? l.castOfferControlOn
                                  : l.castOfferControlOff,
                              emphasis: offer.allowControl,
                            ),
                          ],
                        ),
                      ),
                      if (offer.replacesCurrent) ...[
                        const SizedBox(height: KdTokens.s12),
                        KdBanner(
                          key: const ValueKey('cast-offer-replaces'),
                          tone: KdTone.warning,
                          icon: Icons.swap_horiz_rounded,
                          title: l.castOfferReplaces,
                        ),
                      ],
                      const SizedBox(height: KdTokens.s12),
                      KdCard(
                        color: t.accentSoft,
                        padding: const EdgeInsets.symmetric(
                          horizontal: KdTokens.s16,
                          vertical: 14,
                        ),
                        child: Column(
                          children: [
                            Text(
                              l.hostSasLabel.toUpperCase(),
                              style: text.labelSmall!.copyWith(color: t.accent, letterSpacing: 0.8),
                            ),
                            const SizedBox(height: 4),
                            Semantics(
                              label: '${l.hostSasLabel}: ${offer.sas}',
                              child: SelectableText(
                                offer.sas,
                                textAlign: TextAlign.center,
                                style: monoStyle(
                                  context,
                                  size: 28,
                                  weight: FontWeight.w700,
                                  color: t.textPrimary,
                                  letterSpacing: 7,
                                ),
                              ),
                            ),
                            const SizedBox(height: KdTokens.s8),
                            Text(
                              l.hostSasHint,
                              textAlign: TextAlign.center,
                              style: text.bodySmall!.copyWith(color: t.textSecondary),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: KdTokens.s12),
                      KdCard(
                        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: 14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            HostRequestField(
                              label: l.hostFieldId,
                              child: HostRequestMono(offer.fromId),
                            ),
                            const SizedBox(height: 10),
                            HostRequestField(
                              label: l.hostFieldFingerprint,
                              child: HostRequestFingerprint(offer.fingerprint),
                            ),
                          ],
                        ),
                      ),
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
                        Icon(
                          Icons.timer_outlined,
                          size: 15,
                          color: urgent ? t.warning : t.textTertiary,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          l.hostCountdown(_remaining),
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
                            key: const ValueKey('cast-offer-reject'),
                            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 46)),
                            onPressed: () => _decide(allow: false),
                            child: Text(l.hostReject),
                          ),
                        ),
                        const SizedBox(width: KdTokens.s12),
                        Expanded(
                          child: FilledButton(
                            key: const ValueKey('cast-offer-allow'),
                            style: FilledButton.styleFrom(minimumSize: const Size(0, 46)),
                            onPressed: () => _decide(allow: true),
                            child: Text(l.castOfferAllow),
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

/// One line of the facts about the cast: an icon, what it is about, and the answer.
class _Fact extends StatelessWidget {
  const _Fact({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    this.emphasis = false,
  });

  final IconData icon;
  final String label;
  final String value;

  /// The answer is something to take care about.
  final bool emphasis;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: KdTokens.s12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: emphasis ? t.warning : t.textTertiary),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label.toUpperCase(),
                  style: text.labelSmall!.copyWith(color: t.textTertiary, letterSpacing: 0.8),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: text.bodyLarge!.copyWith(
                    color: t.textPrimary,
                    fontWeight: FontWeight.w500,
                    fontSize: 14,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
