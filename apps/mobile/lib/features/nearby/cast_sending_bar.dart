import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/routes.dart';
import 'cast_send_sheet.dart';
import 'cast_tracker.dart';
import 'nearby_page.dart';

/// Gives everything below it the [CastTracker] of [casts], and keeps a slim bar at the top of
/// every page while this phone shows its screen on another device. The pages go down by the
/// height of the bar, so that nothing lies under it. Without [casts] it adds nothing.
class CastScope extends StatelessWidget {
  const CastScope({
    super.key,
    required this.casts,
    required this.navigatorKey,
    required this.child,
  });

  final CastApi? casts;
  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final casts = this.casts;
    if (casts == null) return child;
    return CastTrackerHost(
      cast: casts,
      builder: (context, tracker) => ListenableBuilder(
        listenable: tracker,
        builder: (context, _) {
          final live = tracker.live;
          final waiting = tracker.awaitingBroadcast;
          final shown = live.isNotEmpty || waiting.isNotEmpty;
          // The same tree whether the bar is up or not, so that the pages keep their state.
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AnimatedSize(
                duration: KdTokens.medium,
                curve: KdTokens.curve,
                alignment: Alignment.topCenter,
                child: !shown
                    ? const SizedBox(width: double.infinity)
                    : CastSendingBar(
                        live: live,
                        waiting: waiting,
                        onStop: () => unawaited(casts.stopSending()),
                        onOpen: () {
                          final navigator = navigatorKey.currentState;
                          if (live.isEmpty) {
                            // Only a cast that waits for the broadcast: its step is the place.
                            final context = navigatorKey.currentContext;
                            if (context != null) {
                              unawaited(
                                showCastSendSheet(
                                  context,
                                  tracker: tracker,
                                  existing: waiting.first,
                                ),
                              );
                            }
                          } else if (navigator != null && NearbyPage.open.value == 0) {
                            unawaited(AppRoutes.openNearbyOn(navigator));
                          }
                        },
                      ),
              ),
              Expanded(
                child: MediaQuery.removePadding(
                  context: context,
                  removeTop: shown,
                  child: child,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// The bar itself: who this phone casts to, and a button to stop. A tap elsewhere on it opens
/// Nearby devices.
class CastSendingBar extends StatelessWidget {
  const CastSendingBar({
    super.key,
    required this.live,
    required this.onStop,
    required this.onOpen,
    this.waiting = const [],
  });

  final List<CastSending> live;

  /// Casts of an iPhone or iPad that wait for the person to start the system broadcast. They
  /// are what the bar tells while nothing is live.
  final List<CastSending> waiting;
  final VoidCallback onStop;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final broadcast = live.isEmpty;
    final name = (broadcast ? waiting : live).first.target.name;
    final title = broadcast
        ? l.castBarBroadcast(name)
        : live.length == 1
        ? l.castBarOne(name)
        : l.castBarMany(name, live.length, live.length - 1);
    final dark = ThemeData.estimateBrightnessForColor(t.accent) == Brightness.dark;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark).copyWith(
        statusBarColor: Colors.transparent,
      ),
      child: Material(
        key: const ValueKey('cast-sending-bar'),
        color: t.accent,
        child: Padding(
          padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
          child: SizedBox(
            height: 48,
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    button: true,
                    liveRegion: true,
                    label:
                        '$title. ${broadcast ? l.castBarBroadcastSemantics(name) : l.castBarOpenSemantics}',
                    excludeSemantics: true,
                    child: InkWell(
                      onTap: onOpen,
                      child: Padding(
                        padding: EdgeInsets.only(
                          left: KdTokens.s16 + MediaQuery.paddingOf(context).left,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              broadcast ? Icons.sensors_rounded : Icons.cast_connected_rounded,
                              size: 20,
                              color: t.onAccent,
                            ),
                            const SizedBox(width: KdTokens.s12),
                            Expanded(
                              child: Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.labelLarge!.copyWith(
                                  color: t.onAccent,
                                  fontSize: 14,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: EdgeInsets.only(
                    right: KdTokens.s8 + MediaQuery.paddingOf(context).right,
                  ),
                  child: Semantics(
                    button: true,
                    label: l.castBarStopSemantics(name),
                    excludeSemantics: true,
                    child: Material(
                      color: t.onAccent.withValues(alpha: 0.18),
                      shape: const StadiumBorder(),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        key: const ValueKey('cast-bar-stop'),
                        onTap: onStop,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minWidth: 72, minHeight: 40),
                          child: Center(
                            widthFactor: 1,
                            heightFactor: 1,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16),
                              child: Text(
                                broadcast ? l.castCancel : l.castStopShort,
                                style: Theme.of(context).textTheme.labelLarge!.copyWith(
                                  color: t.onAccent,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
