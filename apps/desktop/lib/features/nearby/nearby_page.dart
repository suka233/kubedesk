import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'cast_hub.dart';
import 'cast_receive_panel.dart';
import 'cast_send_panel.dart';

/// Width of the content from which sending and receiving sit side by side, and the two
/// placeholder cards share a row.
const double kNearbyWideBreakpoint = 860;

/// Width of the receiving column from which the cast code has its QR code beside it.
const double kCodeBesideQrWidth = 470;

/// Devices close to this one: casting now, and below it the places for the second screen and
/// for sharing a keyboard and mouse, which are not there yet. Each feature is a card with the
/// same header, so the cards that are placeholders now take their body when they arrive.
class NearbyPage extends StatefulWidget {
  const NearbyPage({super.key, required this.onBack, this.hub});

  final VoidCallback onBack;

  /// The state of casting; the running client's when null.
  final CastHub? hub;

  @override
  State<NearbyPage> createState() => _NearbyPageState();
}

class _NearbyPageState extends State<NearbyPage> {
  final ScrollController _scroll = ScrollController();
  late final CastHub _hub = widget.hub ?? CastHub.current;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): widget.onBack},
      child: Focus(
        autofocus: true,
        child: ColoredBox(
          color: t.canvas,
          child: Column(
            children: [
              _Header(title: l.nearbyTitle, subtitle: l.nearbySubtitle, onBack: widget.onBack),
              AnimatedBuilder(
                animation: _scroll,
                builder: (context, _) => AnimatedContainer(
                  duration: KdTokens.fast,
                  height: 1,
                  color: _scroll.hasClients && _scroll.offset > 2 ? t.outline : Colors.transparent,
                ),
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final wide = constraints.maxWidth >= kNearbyWideBreakpoint + 56;
                    return Scrollbar(
                      controller: _scroll,
                      child: SingleChildScrollView(
                        controller: _scroll,
                        padding: EdgeInsets.fromLTRB(
                          wide ? 28 : 16,
                          KdTokens.s8,
                          wide ? 28 : 16,
                          KdTokens.s32,
                        ),
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 1120),
                            child: _Body(hub: _hub, wide: wide),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Body extends StatelessWidget {
  const _Body({required this.hub, required this.wide});

  final CastHub hub;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    const gutter = KdTokens.s16;
    final secondScreen = KdFeatureCard(
      key: const ValueKey('nearby-second-screen'),
      icon: Icons.add_to_queue_rounded,
      title: l.nearbySecondScreenTitle,
      description: l.nearbySecondScreenBody,
      badge: KdSoonBadge(l.nearbyComingSoon),
    );
    final keyboard = KdFeatureCard(
      key: const ValueKey('nearby-keyboard'),
      icon: Icons.mouse_outlined,
      title: l.nearbyKeyboardTitle,
      description: l.nearbyKeyboardBody,
      badge: KdSoonBadge(l.nearbyComingSoon),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _CastCard(hub: hub, wide: wide),
        const SizedBox(height: gutter),
        if (wide)
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: secondScreen),
                const SizedBox(width: gutter),
                Expanded(child: keyboard),
              ],
            ),
          )
        else ...[
          secondScreen,
          const SizedBox(height: gutter),
          keyboard,
        ],
      ],
    );
  }
}

class _CastCard extends StatelessWidget {
  const _CastCard({required this.hub, required this.wide});

  final CastHub hub;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return ListenableBuilder(
      listenable: hub,
      builder: (context, _) {
        final live = hub.live.length;
        final receiving = hub.receiver.current != null;
        final status = live > 0
            ? l.castPhaseLive(hub.live.first.target.name)
            : receiving
            ? l.castReceivingNow(hub.receiver.current!.fromName)
            : null;
        return KdFeatureCard(
          key: const ValueKey('nearby-cast'),
          icon: Icons.cast_connected_rounded,
          title: l.castTitle,
          description: l.castBody,
          bodyPadding: const EdgeInsets.only(top: KdTokens.s20),
          trailing: status == null
              ? null
              : ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 260),
                  child: KdStatusPill(label: status, tone: KdTone.success),
                ),
          child: wide
              ? LayoutBuilder(
                  builder: (context, constraints) {
                    // The receiving column's share of the card, less its padding and gap.
                    final receiving = (constraints.maxWidth - 41) * 10 / 21;
                    return IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(flex: 11, child: CastSendPanel(hub: hub)),
                          const SizedBox(width: KdTokens.s20),
                          VerticalDivider(width: 1, thickness: 1, color: t.outline),
                          const SizedBox(width: KdTokens.s20),
                          Expanded(
                            flex: 10,
                            child: CastReceivePanel(
                              hub: hub,
                              codeBesideQr: receiving >= kCodeBesideQrWidth,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    CastSendPanel(hub: hub),
                    const SizedBox(height: KdTokens.s20),
                    Divider(height: 1, color: t.outline),
                    const SizedBox(height: KdTokens.s20),
                    LayoutBuilder(
                      builder: (context, constraints) => CastReceivePanel(
                        hub: hub,
                        codeBesideQr: constraints.maxWidth >= kCodeBesideQrWidth,
                      ),
                    ),
                  ],
                ),
        );
      },
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.title, required this.subtitle, required this.onBack});

  final String title;
  final String subtitle;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(KdTokens.s24, KdTokens.s16, KdTokens.s24, KdTokens.s12),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1120),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              KdIconButton(
                key: const ValueKey('nearby-back'),
                icon: Icons.arrow_back_rounded,
                tooltip: context.l10n.nearbyBack,
                onPressed: onBack,
                size: 36,
                iconSize: 20,
              ),
              const SizedBox(width: KdTokens.s8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Semantics(header: true, child: Text(title, style: text.headlineSmall)),
                    ),
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodyMedium!.copyWith(color: t.textTertiary),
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
