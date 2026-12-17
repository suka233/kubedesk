import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../../l10n/l10n.dart';
import 'kvm_card.dart';
import 'kvm_hub.dart';

/// The card of keyboard and mouse sharing on the Nearby devices page: the header that every
/// feature has, with what is going on in it on the right, and [KvmCard] as its body.
class KvmFeatureCard extends StatelessWidget {
  const KvmFeatureCard({super.key, this.hub, this.settingsOpen = false});

  /// The state of sharing; the running client's when null.
  final KvmHub? hub;
  final bool settingsOpen;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final shared = hub ?? KvmHub.current;
    return ListenableBuilder(
      listenable: shared,
      builder: (context, _) {
        final state = shared.state;
        final peer = shared.peer?.name ?? l.kvmPeerUnknown;
        final status = switch (state.role) {
          KvmRole.sending => l.kvmStatusSending(peer),
          KvmRole.receiving => l.kvmStatusReceiving(peer),
          KvmRole.idle => null,
        };
        return KdFeatureCard(
          key: const ValueKey('nearby-keyboard'),
          icon: Icons.mouse_outlined,
          title: l.nearbyKeyboardTitle,
          description: l.nearbyKeyboardBody,
          bodyPadding: const EdgeInsets.only(top: KdTokens.s20),
          trailing: status == null
              ? null
              : ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 260),
                  child: KdStatusPill(
                    label: status,
                    tone: state.role == KvmRole.sending ? KdTone.accent : KdTone.warning,
                  ),
                ),
          child: KvmCard(hub: shared, settingsOpen: settingsOpen),
        );
      },
    );
  }
}
