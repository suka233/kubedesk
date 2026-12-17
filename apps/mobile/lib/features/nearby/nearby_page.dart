import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'cast_receive_section.dart';
import 'cast_send_section.dart';
import 'cast_tracker.dart';
import 'second_screen_section.dart';

/// Name of the route of the page, so that others can tell whether it is open.
const String nearbyRouteName = 'nearby';

/// Width from which the cast card puts sending and receiving side by side.
const double kNearbyWideBreakpoint = 720;

/// Devices close to this one: casting, being the second screen of a computer, and the card for
/// sharing a keyboard and mouse, which is done on a computer. Each feature is a card with the
/// same header.
class NearbyPage extends StatefulWidget {
  const NearbyPage({super.key});

  /// How many copies of the page are open.
  static final ValueNotifier<int> open = ValueNotifier(0);

  @override
  State<NearbyPage> createState() => _NearbyPageState();
}

class _NearbyPageState extends State<NearbyPage> {
  @override
  void initState() {
    super.initState();
    NearbyPage.open.value++;
  }

  @override
  void dispose() {
    NearbyPage.open.value--;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final tracker = CastTracker.of(context);
    return KdPage(
      title: l.nearbyTitle,
      // Opened from another page it has the way back; shown first on its own, the title gets its
      // margin instead.
      showBack: Navigator.canPop(context),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= kNearbyWideBreakpoint;
          const gutter = KdTokens.s16;
          final cast = KdFeatureCard(
            key: const ValueKey('nearby-cast'),
            icon: Icons.cast_connected_rounded,
            title: l.castTitle,
            description: l.castBody,
            padding: const EdgeInsets.all(KdTokens.s16),
            bodyPadding: const EdgeInsets.only(top: KdTokens.s20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // What is showing on this phone comes first, whatever the layout.
                ListenableBuilder(
                  listenable: tracker,
                  builder: (context, _) {
                    final incoming = tracker.receiver.current;
                    return incoming == null
                        ? const SizedBox.shrink()
                        : Padding(
                            padding: const EdgeInsets.only(bottom: KdTokens.s20),
                            child: CastReceivingNow(incoming: incoming),
                          );
                  },
                ),
                if (wide)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: CastSendSection(tracker: tracker)),
                      const SizedBox(width: KdTokens.s20),
                      Expanded(child: CastReceiveSection(tracker: tracker)),
                    ],
                  )
                else ...[
                  CastSendSection(tracker: tracker),
                  const SizedBox(height: KdTokens.s24),
                  CastReceiveSection(tracker: tracker),
                ],
              ],
            ),
          );
          final secondScreen = KdFeatureCard(
            key: const ValueKey('nearby-second-screen'),
            icon: Icons.add_to_queue_rounded,
            title: l.nearbySecondScreenTitle,
            description: l.nearbySecondScreenBody,
            padding: const EdgeInsets.all(KdTokens.s16),
            bodyPadding: const EdgeInsets.only(top: KdTokens.s20),
            child: const SecondScreenSection(),
          );
          final keyboard = KdFeatureCard(
            key: const ValueKey('nearby-keyboard'),
            icon: Icons.mouse_outlined,
            title: l.nearbyKeyboardTitle,
            // Nothing to set up here: the card says where this is done, calmly, as a card whose
            // feature is somewhere else and not as a problem.
            description: l.nearbyKvmOnlyDesktop,
            badge: KdSoonBadge(l.nearbyKvmOnlyDesktopTitle),
            padding: const EdgeInsets.all(KdTokens.s16),
          );
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(
              KdTokens.s16,
              KdTokens.s4,
              KdTokens.s16,
              KdTokens.s32,
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1000),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(bottom: KdTokens.s16),
                      child: Text(
                        l.nearbySubtitle,
                        style: Theme.of(context).textTheme.bodyMedium!.copyWith(
                          color: t.textSecondary,
                        ),
                      ),
                    ),
                    cast,
                    const SizedBox(height: gutter),
                    if (wide)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: secondScreen),
                          const SizedBox(width: gutter),
                          Expanded(child: keyboard),
                        ],
                      )
                    else ...[
                      secondScreen,
                      const SizedBox(height: gutter),
                      keyboard,
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
