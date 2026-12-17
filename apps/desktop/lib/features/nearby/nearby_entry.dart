import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../home/home_navigation.dart';
import 'cast_hub.dart';

/// Window width below which the header entry drops its label.
const double _kCompactWidth = 640;

/// The way to the Nearby devices page, in the header of the home page. A dot on it tells that
/// this computer is casting or receiving a cast right now.
class NearbyEntry extends StatelessWidget {
  const NearbyEntry({super.key, this.hub});

  /// The state of casting; the running client's when null.
  final CastHub? hub;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final compact = MediaQuery.sizeOf(context).width < _kCompactWidth;
    final shared = hub ?? CastHub.current;
    return ListenableBuilder(
      listenable: shared,
      builder: (context, _) {
        final active = shared.live.isNotEmpty || shared.receiver.current != null;
        final dot = active
            ? Container(
                key: const ValueKey('nearby-entry-dot'),
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: t.success,
                  shape: BoxShape.circle,
                  border: Border.all(color: t.canvas, width: 1.5),
                ),
              )
            : null;
        if (compact) {
          return KdIconButton(
            key: const ValueKey('nearby-entry'),
            icon: Icons.devices_rounded,
            tooltip: l.nearbyEntryTooltip,
            size: 36,
            iconSize: 20,
            badge: dot,
            onPressed: HomeNavigation.openNearby,
          );
        }
        return TextButton.icon(
          key: const ValueKey('nearby-entry'),
          style: TextButton.styleFrom(
            minimumSize: const Size(0, 36),
            padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12),
          ),
          onPressed: HomeNavigation.openNearby,
          icon: Stack(
            clipBehavior: Clip.none,
            children: [
              const Icon(Icons.devices_rounded, size: 18),
              if (dot != null) Positioned(top: -2, right: -3, child: dot),
            ],
          ),
          label: Text(l.nearbyEntryTooltip),
        );
      },
    );
  }
}
