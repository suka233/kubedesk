import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../home/home_styles.dart';
import 'host_approval_widgets.dart';

/// What the approval page tells about a device that wants to cast to this phone: who it is, what
/// it shows, whether the sound comes along, whether the picture may be operated, and what
/// allowing does to a cast that is showing already.
class CastOfferContent extends StatelessWidget {
  const CastOfferContent({super.key, required this.offer});

  final CastOffer offer;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Column(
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
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: Text(
                  l.castOfferHeadline(offer.fromName),
                  key: const ValueKey('host-approval-headline'),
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
          padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: KdTokens.s4),
          child: Column(
            children: [
              _Fact(
                key: const ValueKey('cast-offer-source'),
                icon: Icons.desktop_windows_outlined,
                label: l.castOfferSource,
                value: offer.sourceName,
              ),
              const Divider(height: 1),
              _Fact(
                key: const ValueKey('cast-offer-sound'),
                icon: offer.withAudio ? Icons.volume_up_outlined : Icons.volume_off_outlined,
                label: l.castOfferSound,
                value: offer.withAudio ? l.castOfferSoundOn : l.castOfferSoundOff,
              ),
              const Divider(height: 1),
              _Fact(
                key: const ValueKey('cast-offer-control'),
                icon: offer.allowControl ? Icons.touch_app_outlined : Icons.visibility_outlined,
                label: l.castOfferControl,
                value: offer.allowControl ? l.castOfferControlOn : l.castOfferControlOff,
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
        // A cast that a person allows has a code the sender shows too: it tells that the one who
        // asks is the one the sender chose.
        if (offer.sas.isNotEmpty) ...[
          const SizedBox(height: KdTokens.s12),
          KdSafetyCode(
            key: const ValueKey('cast-offer-sas'),
            code: offer.sas,
            title: l.nearbySasTitle,
            hint: l.nearbySasReceiverHint(offer.fromName),
          ),
        ],
        const SizedBox(height: KdTokens.s12),
        KdCard(
          padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              HostApprovalField(
                label: l.hostFieldId,
                child: SelectableText(
                  offer.fromId,
                  style: monoStyle(context, size: 14.5, weight: FontWeight.w500),
                ),
              ),
              const SizedBox(height: KdTokens.s12),
              HostApprovalField(
                label: l.hostFieldFingerprint,
                child: HostApprovalFingerprint(offer.fingerprint),
              ),
            ],
          ),
        ),
      ],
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
                  label,
                  style: text.labelMedium!.copyWith(color: t.textTertiary, letterSpacing: 0.2),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: text.bodyLarge!.copyWith(
                    color: t.textPrimary,
                    fontWeight: FontWeight.w500,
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
