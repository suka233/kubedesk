import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'second_screen_sheet.dart';
import 'second_screen_texts.dart';
import 'second_screen_watch.dart';

/// The body of the second screen card: where this device stands (a phone or a tablet is the
/// second screen of a computer, and cannot host one), the way to become the second screen of a
/// computer, and the second screens that are set up now, each with its phase and the way to stop
/// it.
class SecondScreenSection extends StatefulWidget {
  const SecondScreenSection({super.key, this.api});

  /// The second screens of the running client when null.
  final SecondScreenApi? api;

  @override
  State<SecondScreenSection> createState() => _SecondScreenSectionState();
}

class _SecondScreenSectionState extends State<SecondScreenSection> {
  late final SecondScreenApi _api = widget.api ?? KubeDeskClient.instance.secondScreen;
  late final SecondScreenWatch _watch = SecondScreenWatch(_api);

  @override
  void dispose() {
    _watch.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ListenableBuilder(
      listenable: _watch,
      builder: (context, _) {
        final screens = [
          for (final s in _watch.sessions)
            if (s.role == SecondScreenRole.display) s,
        ];
        final end = _watch.lastEnd;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!_watch.hostSupport.supported) ...[
              KdBanner(
                key: const ValueKey('second-needs-host'),
                tone: KdTone.neutral,
                icon: Icons.info_outline_rounded,
                title: l.secondNeedsHostTitle,
                message: l.secondSupportPhoneBody,
              ),
              const SizedBox(height: KdTokens.s16),
            ],
            if (end != null) ...[
              KdBanner(
                key: const ValueKey('second-end-note'),
                tone: KdTone.neutral,
                icon: Icons.add_to_queue_rounded,
                title: l.secondViewerEnded,
                message: '${end.peerName}: ${secondEndedText(l, end.reason)}',
                actions: [
                  OutlinedButton(onPressed: _watch.dismissEnd, child: Text(l.castDismiss)),
                ],
              ),
              const SizedBox(height: KdTokens.s16),
            ],
            if (screens.isNotEmpty) ...[
              KdSectionHeader(l.secondSessionsTitle.toUpperCase()),
              KdListGroup(
                children: [
                  for (final s in screens)
                    _SessionRow(
                      key: ValueKey('second-session-${s.id}'),
                      screen: s,
                      phase: _watch.phaseOf(s),
                      onStop: () => unawaited(_watch.stop(s)),
                    ),
                ],
              ),
              const SizedBox(height: KdTokens.s16),
            ],
            KdSectionHeader(l.secondDisplayTitle.toUpperCase()),
            KdListGroup(
              children: [
                KdNavRow(
                  key: const ValueKey('second-open'),
                  icon: Icons.desktop_windows_outlined,
                  title: l.secondDisplayAction,
                  subtitle: l.secondDisplayBody,
                  tone: KdTone.accent,
                  minHeight: 64,
                  onTap: () => unawaited(showSecondScreenSheet(context, api: _api)),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

/// A second screen that is set up: whose it is, where it sits, how it is doing, and Stop.
class _SessionRow extends StatelessWidget {
  const _SessionRow({
    super.key,
    required this.screen,
    required this.phase,
    required this.onStop,
  });

  final SecondScreenSession screen;
  final SecondScreenPhase phase;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final live = phase == SecondScreenPhase.live;
    final waiting =
        phase == SecondScreenPhase.connecting ||
        phase == SecondScreenPhase.waitingApproval ||
        phase == SecondScreenPhase.reconnecting;
    final tone = live
        ? KdTone.success
        : phase == SecondScreenPhase.reconnecting
        ? KdTone.warning
        : KdTone.neutral;
    final detail = [
      secondPhaseLabel(l, phase),
      if (screen.pixelWidth > 0) secondSessionDetail(l, screen),
    ].join(' · ');
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 72),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: KdTokens.s8),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: tone.background(t),
                borderRadius: BorderRadius.circular(KdTokens.rControl),
              ),
              child: waiting
                  ? Padding(
                      padding: const EdgeInsets.all(11),
                      child: CircularProgressIndicator(
                        strokeWidth: 2.5,
                        color: tone == KdTone.warning ? t.warning : t.accent,
                      ),
                    )
                  : Icon(Icons.add_to_queue_rounded, size: 21, color: tone.foreground(t)),
            ),
            const SizedBox(width: KdTokens.s12),
            Expanded(
              child: Semantics(
                liveRegion: true,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l.secondSessionDisplay(screen.peerName),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodyLarge!.copyWith(
                        fontWeight: FontWeight.w600,
                        color: t.textPrimary,
                      ),
                    ),
                    Text(
                      detail,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodySmall!.copyWith(color: t.textTertiary),
                    ),
                    if (phase == SecondScreenPhase.waitingApproval && screen.sas != null) ...[
                      const SizedBox(height: KdTokens.s4),
                      KdSafetyCode(
                        key: ValueKey('second-sas-${screen.id}'),
                        code: screen.sas!,
                        title: l.nearbySasTitle,
                        dense: true,
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(width: KdTokens.s8),
            TextButton(
              key: ValueKey('second-stop-${screen.id}'),
              style: TextButton.styleFrom(
                minimumSize: const Size(64, kdMinTouchTarget),
                foregroundColor: t.danger,
              ),
              onPressed: onStop,
              child: Text(l.secondStop),
            ),
          ],
        ),
      ),
    );
  }
}
