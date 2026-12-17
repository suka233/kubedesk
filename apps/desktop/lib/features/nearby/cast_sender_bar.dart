import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../home/home_navigation.dart';
import 'cast_hub.dart';

/// The line that says who this computer casts to: "Casting to Living Room PC", with the way
/// to stop it. [CastSenderBar] and the small window on top of all others
/// ([CastSenderPanelPage]) both use it.
String castSenderTitle(AppLocalizations l, List<CastSending> casts) {
  final first = casts.first.target.name;
  return casts.length == 1
      ? l.castBarOne(first)
      : l.castBarMany(first, casts.length, casts.length - 1);
}

/// Slim bar at the top of every window while this computer shows its screen on other devices:
/// who gets it, what is shown, and buttons to open Nearby devices and to stop. A cast that is
/// still connecting does not show: the dialog that started it says how that goes.
class CastSenderBar extends StatelessWidget {
  const CastSenderBar({super.key, this.hub});

  /// The state of casting; the running client's when null.
  final CastHub? hub;

  @override
  Widget build(BuildContext context) {
    final shared = hub ?? CastHub.current;
    return ListenableBuilder(
      listenable: shared,
      builder: (context, _) {
        final casts = shared.live;
        return AnimatedSize(
          duration: KdTokens.medium,
          curve: KdTokens.curve,
          alignment: Alignment.topCenter,
          child: casts.isEmpty
              ? const SizedBox(width: double.infinity)
              : _Bar(hub: shared, casts: casts),
        );
      },
    );
  }
}

class _Bar extends StatelessWidget {
  const _Bar({required this.hub, required this.casts});

  final CastHub hub;
  final List<CastSending> casts;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final title = castSenderTitle(l, casts);
    final sources = {for (final c in casts) c.source.name}.join(', ');
    return Semantics(
      container: true,
      liveRegion: true,
      label: title,
      child: Container(
        key: const ValueKey('cast-sender-bar'),
        width: double.infinity,
        constraints: const BoxConstraints(minHeight: 40),
        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: 4),
        decoration: BoxDecoration(
          color: t.accentSoft,
          border: Border(bottom: BorderSide(color: t.accent.withValues(alpha: 0.3))),
        ),
        child: Row(
          children: [
            const KdStatusDot(tone: KdTone.accent, pulse: true, size: 8),
            const SizedBox(width: KdTokens.s12),
            Icon(Icons.cast_connected_rounded, size: 18, color: t.accent),
            const SizedBox(width: KdTokens.s8),
            Expanded(
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: title,
                      style: text.labelLarge!.copyWith(color: t.textPrimary),
                    ),
                    TextSpan(
                      text: '  ·  ${l.castBarSource(sources)}',
                      style: text.bodySmall!.copyWith(color: t.textSecondary),
                    ),
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: KdTokens.s8),
            TextButton(
              key: const ValueKey('cast-sender-open'),
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 30),
                padding: const EdgeInsets.symmetric(horizontal: 10),
              ),
              onPressed: HomeNavigation.openNearby,
              child: Text(l.castBarOpen),
            ),
            const SizedBox(width: KdTokens.s4),
            OutlinedButton(
              key: const ValueKey('cast-sender-stop'),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, 30),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                foregroundColor: t.danger,
                side: BorderSide(color: t.danger.withValues(alpha: 0.5)),
              ),
              onPressed: () => unawaited(hub.stopAll().catchError((Object _) {})),
              child: Text(casts.length > 1 ? l.castStopAll : l.castStopShort),
            ),
          ],
        ),
      ),
    );
  }
}
