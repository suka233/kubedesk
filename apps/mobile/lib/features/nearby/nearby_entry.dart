import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/routes.dart';
import 'cast_tracker.dart';

/// The row of the home page that opens Nearby devices. A pill on it tells what is going on
/// there: this phone casts, or it is ready to receive a cast.
class NearbyEntryCard extends StatelessWidget {
  const NearbyEntryCard({super.key});

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final tracker = CastTracker.maybeOf(context);
    return KdListGroup(
      children: [
        KdNavRow(
          key: const ValueKey('home-nearby'),
          icon: Icons.devices_rounded,
          title: l.nearbyTitle,
          subtitle: l.nearbyEntrySubtitle,
          tone: KdTone.accent,
          minHeight: 64,
          trailing: tracker == null ? null : _Status(tracker: tracker),
          onTap: () => unawaited(AppRoutes.openNearby(context)),
        ),
      ],
    );
  }
}

class _Status extends StatelessWidget {
  const _Status({required this.tracker});

  final CastTracker tracker;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return ListenableBuilder(
      listenable: tracker,
      builder: (context, _) {
        final casting = tracker.live.isNotEmpty;
        // An iPhone or iPad with a cast prepared waits for the person to start the broadcast.
        final waiting = !casting && tracker.awaitingBroadcast.isNotEmpty;
        final label = casting
            ? l.nearbyStatusCasting
            : waiting
            ? l.nearbyStatusBroadcast
            : (tracker.receiver.receiving ? l.nearbyStatusReceiving : null);
        // The pill gives way (and ends in dots) before the title does, at a large text size.
        return ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 132),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (label != null) ...[
                Flexible(
                  child: KdStatusPill(
                    key: const ValueKey('home-nearby-status'),
                    label: label,
                    tone: casting || waiting ? KdTone.accent : KdTone.success,
                    pulse: casting || waiting,
                  ),
                ),
                const SizedBox(width: KdTokens.s4),
              ],
              Icon(Icons.chevron_right_rounded, color: t.textTertiary),
            ],
          ),
        );
      },
    );
  }
}
