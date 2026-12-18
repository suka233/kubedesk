import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import '../home/home_navigation.dart';
import 'cast_hub.dart';
import 'cast_texts.dart';
import 'second_screen_dialogs.dart';
import 'second_screen_hub.dart';
import 'second_screen_texts.dart';
import 'virtual_display_driver_dialogs.dart';
import 'virtual_display_driver_texts.dart';

/// The second screen card of the Nearby devices page: what this computer can do (it hosts second
/// screens where it has a virtual display, and is always able to be one), the second screens
/// that are set up now, the devices that could be made one, and the way to become the second
/// screen of another computer.
class SecondScreenFeatureCard extends StatelessWidget {
  const SecondScreenFeatureCard({super.key, this.hub, this.casts, this.driver, this.wide = true});

  /// The state of second screens, and of casting (whose devices can be made second screens); the
  /// running client's when null.
  final SecondScreenHub? hub;
  final CastHub? casts;

  /// The virtual display driver that a computer without it is offered to install; the running
  /// client's when null.
  final VirtualDisplayDriverApi? driver;

  /// The two halves sit side by side.
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final shared = hub ?? SecondScreenHub.current;
    final castHub = casts ?? CastHub.current;
    return ListenableBuilder(
      listenable: shared,
      builder: (context, _) {
        final live = [
          for (final s in shared.sessions)
            if (shared.phaseOf(s) == SecondScreenPhase.live) s,
        ];
        return KdFeatureCard(
          key: const ValueKey('nearby-second-screen'),
          icon: Icons.add_to_queue_rounded,
          title: l.nearbySecondScreenTitle,
          description: l.nearbySecondScreenBody,
          bodyPadding: const EdgeInsets.only(top: KdTokens.s20),
          trailing: live.isEmpty
              ? null
              : ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 260),
                  child: KdStatusPill(label: l.secondPhaseLive, tone: KdTone.success),
                ),
          child: _Body(hub: shared, casts: castHub, driver: driver, wide: wide),
        );
      },
    );
  }
}

class _Body extends StatelessWidget {
  const _Body({required this.hub, required this.casts, required this.driver, required this.wide});

  final SecondScreenHub hub;
  final CastHub casts;
  final VirtualDisplayDriverApi? driver;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final support = hub.hostSupport;
    final end = hub.lastEnd;
    final use = _UsePanel(hub: hub, casts: casts);
    final become = _BecomePanel(hub: hub);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!support.supported) ...[
          _SupportBanner(support: support, driver: driver),
          const SizedBox(height: KdTokens.s16),
        ],
        if (end != null) ...[
          KdBanner(
            key: const ValueKey('second-end-note'),
            tone: KdTone.neutral,
            icon: Icons.add_to_queue_rounded,
            title: '${l.secondViewerEnded} · ${end.peerName}',
            message: secondEndedText(l, end.reason),
            actions: [TextButton(onPressed: hub.dismissEnd, child: Text(l.castDismiss))],
          ),
          const SizedBox(height: KdTokens.s16),
        ],
        if (hub.sessions.isNotEmpty) ...[
          _SectionLabel(l.secondSessionsTitle),
          for (final s in hub.sessions)
            _SessionRow(key: ValueKey('second-session-${s.id}'), hub: hub, screen: s),
          const SizedBox(height: KdTokens.s16),
        ],
        if (wide)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: use),
              const SizedBox(width: KdTokens.s24),
              Expanded(child: become),
            ],
          )
        else ...[
          use,
          const SizedBox(height: KdTokens.s20),
          become,
        ],
      ],
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.title);

  final String title;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: KdTokens.s8, bottom: KdTokens.s4),
    child: Text(
      title.toUpperCase(),
      style: Theme.of(
        context,
      ).textTheme.labelSmall!.copyWith(color: context.kd.textTertiary, letterSpacing: 0.5),
    ),
  );
}

/// Why this computer cannot host a second screen, and what to do about it. Without the virtual
/// display driver, the step is to install it, where there is a driver to install.
class _SupportBanner extends StatelessWidget {
  const _SupportBanner({required this.support, required this.driver});

  final SecondScreenHostSupport support;

  /// The driver to install; the running client's when null.
  final VirtualDisplayDriverApi? driver;

  @override
  Widget build(BuildContext context) {
    if (support.reason != 'noDriver') return _banner(context, null, null);
    final api = driver ?? currentVirtualDisplayDriver();
    if (api == null) return _banner(context, null, null);
    // The state of the driver decides what is offered, and is followed while it changes: the
    // button is busy while the driver is installed, and the banner goes when support comes.
    return StreamBuilder<VirtualDisplayDriverState>(
      initialData: api.state,
      stream: api.stateChanges,
      builder: (context, snapshot) => _banner(context, api, snapshot.data ?? api.state),
    );
  }

  Widget _banner(
    BuildContext context,
    VirtualDisplayDriverApi? api,
    VirtualDisplayDriverState? state,
  ) {
    final l = context.l10n;
    final info = describeHostSupport(l, support.reason, driver: state);
    final busy = state == VirtualDisplayDriverState.busy;
    return KdBanner(
      key: const ValueKey('second-host-support'),
      tone: info.tone,
      icon: info.icon,
      title: info.title,
      message: info.body,
      actions: [
        if (info.installsDriver)
          _InstallDriverButton(
            busy: busy,
            onPressed: () => unawaited(
              showInstallVirtualDisplayDriverDialog(context, driver: api),
            ),
          ),
        if (info.opensSettings)
          OutlinedButton(
            key: const ValueKey('second-open-settings'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, KdTokens.compactControlHeight),
            ),
            onPressed: () => HomeNavigation.openSettings(at: info.settingsItem),
            child: Text(l.secondSupportOpenSettings),
          ),
      ],
    );
  }
}

/// "Install driver"; while the driver is being installed it says so and cannot be pressed again.
class _InstallDriverButton extends StatelessWidget {
  const _InstallDriverButton({required this.busy, required this.onPressed});

  final bool busy;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return FilledButton(
      key: const ValueKey('second-install-driver'),
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, KdTokens.compactControlHeight),
        // Busy is a state of its own, not a greyed-out button.
        disabledBackgroundColor: busy ? t.accentSoft : null,
        disabledForegroundColor: busy ? t.accent : null,
      ),
      onPressed: busy ? null : onPressed,
      child: busy
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox.square(
                  dimension: 14,
                  child: CircularProgressIndicator(strokeWidth: 2, color: t.accent),
                ),
                const SizedBox(width: KdTokens.s8),
                Text(l.secondSupportInstallingDriver),
              ],
            )
          : Text(l.secondSupportInstallDriver),
    );
  }
}

/// Another device becomes a second screen of this computer.
class _UsePanel extends StatelessWidget {
  const _UsePanel({required this.hub, required this.casts});

  final SecondScreenHub hub;
  final CastHub casts;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final text = Theme.of(context).textTheme;
    final t = context.kd;
    return ListenableBuilder(
      listenable: casts,
      builder: (context, _) {
        final supported = hub.hostSupport.supported;
        final targets = sortedTargets(casts.targets);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              header: true,
              child: Text(l.secondUseTitle, style: text.titleSmall),
            ),
            const SizedBox(height: 2),
            Text(l.secondUseBody, style: text.bodySmall!.copyWith(color: t.textTertiary)),
            const SizedBox(height: KdTokens.s12),
            if (!supported)
              const SizedBox.shrink()
            else if (targets.isEmpty)
              Container(
                key: const ValueKey('second-use-empty'),
                decoration: BoxDecoration(
                  color: t.surfaceSunken,
                  borderRadius: BorderRadius.circular(KdTokens.rCard - 2),
                  border: Border.all(color: t.outline),
                ),
                child: casts.targetsKnown
                    ? KdEmptyState(
                        icon: Icons.add_to_queue_rounded,
                        title: l.secondUseEmptyTitle,
                        message: l.secondUseEmptyBody,
                      )
                    : Padding(
                        padding: const EdgeInsets.all(KdTokens.s16),
                        child: Text(
                          l.castSearching,
                          style: text.bodyMedium!.copyWith(color: t.textSecondary),
                        ),
                      ),
              )
            else
              for (final target in targets)
                _UseRow(key: ValueKey('second-target-${target.id}'), hub: hub, target: target),
          ],
        );
      },
    );
  }
}

class _UseRow extends StatelessWidget {
  const _UseRow({super.key, required this.hub, required this.target});

  final SecondScreenHub hub;
  final CastTarget target;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final platform = castPlatform(target.platform);
    final offline = target.online == false;
    final ready = target.acceptsCasts && !offline;
    return Container(
      constraints: const BoxConstraints(minHeight: 56),
      padding: const EdgeInsets.symmetric(horizontal: KdTokens.s8, vertical: 6),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: offline ? t.surfaceSunken : t.accentSoft,
              borderRadius: BorderRadius.circular(KdTokens.rControl - 2),
            ),
            child: Icon(
              platformIcon(platform),
              size: 18,
              color: offline ? t.textTertiary : t.accent,
            ),
          ),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  target.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodyLarge!.copyWith(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: offline ? t.textTertiary : t.textPrimary,
                  ),
                ),
                Text(
                  [
                    if (platform != DevicePlatform.unknown) platformLabel(context, platform),
                    if (offline)
                      l.castTargetOffline
                    else if (ready)
                      l.castTargetReady
                    else
                      l.castTargetNotReady,
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodySmall!.copyWith(color: t.textTertiary),
                ),
              ],
            ),
          ),
          const SizedBox(width: KdTokens.s8),
          ready
              ? FilledButton(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, KdTokens.compactControlHeight),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                  ),
                  onPressed: () => unawaited(
                    showUseAsSecondScreenDialog(context, target: target, hub: hub),
                  ),
                  child: Text(l.secondUseAction),
                )
              : OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, KdTokens.compactControlHeight),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                  ),
                  onPressed: offline
                      ? null
                      : () => unawaited(
                          showUseAsSecondScreenDialog(context, target: target, hub: hub),
                        ),
                  child: Text(l.secondUseAction),
                ),
        ],
      ),
    );
  }
}

/// This computer becomes a second screen of another computer.
class _BecomePanel extends StatelessWidget {
  const _BecomePanel({required this.hub});

  final SecondScreenHub hub;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final text = Theme.of(context).textTheme;
    final t = context.kd;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(l.secondDisplayTitle, style: text.titleSmall),
        ),
        const SizedBox(height: 2),
        Text(l.secondDisplayBody, style: text.bodySmall!.copyWith(color: t.textTertiary)),
        const SizedBox(height: KdTokens.s12),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            key: const ValueKey('second-open'),
            onPressed: () => unawaited(showBecomeSecondScreenDialog(context, hub: hub)),
            icon: const Icon(Icons.desktop_windows_outlined, size: 18),
            label: Text(l.secondDisplayAction),
          ),
        ),
      ],
    );
  }
}

/// A second screen that is set up: whose it is, where it sits, how it is doing, and Stop.
class _SessionRow extends StatelessWidget {
  const _SessionRow({super.key, required this.hub, required this.screen});

  final SecondScreenHub hub;
  final SecondScreenSession screen;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final phase = hub.phaseOf(screen);
    final host = screen.role == SecondScreenRole.host;
    final live = phase == SecondScreenPhase.live;
    final waiting = phase == SecondScreenPhase.reconnecting;
    final tone = live
        ? KdTone.success
        : waiting
        ? KdTone.warning
        : KdTone.accent;
    final title = host
        ? l.secondSessionHost(screen.peerName)
        : l.secondSessionDisplay(screen.peerName);
    return Container(
      margin: const EdgeInsets.only(bottom: KdTokens.s8),
      padding: const EdgeInsets.fromLTRB(KdTokens.s12, 10, KdTokens.s8, 10),
      decoration: BoxDecoration(
        color: tone.background(t),
        borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
        border: Border.all(color: tone.foreground(t).withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          KdStatusDot(tone: tone, pulse: !live, size: 9),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodyLarge!.copyWith(fontSize: 14, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 1),
                Text(
                  [
                    secondPhaseLabel(l, phase),
                    if (screen.pixelWidth > 0) secondSessionDetail(l, screen),
                  ].join(' · '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodySmall!.copyWith(color: t.textSecondary),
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
          const SizedBox(width: KdTokens.s8),
          if (host && phase != SecondScreenPhase.ended)
            TextButton(
              key: ValueKey('second-side-${screen.id}'),
              onPressed: () => unawaited(_pickSide(context)),
              child: Text(l.secondChangeSide),
            ),
          OutlinedButton(
            key: ValueKey('second-stop-${screen.id}'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, KdTokens.compactControlHeight),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              foregroundColor: t.danger,
            ),
            onPressed: () => unawaited(screen.stop().catchError((Object _) {})),
            child: Text(l.secondStop),
          ),
        ],
      ),
    );
  }

  Future<void> _pickSide(BuildContext context) async {
    final l = context.l10n;
    final picked = await showDialog<KdSide>(
      context: context,
      builder: (context) => KdDialog(
        title: l.secondChangeSide,
        icon: Icons.add_to_queue_rounded,
        maxWidth: 380,
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(l.actionCancel))],
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              l.secondSideHostPrompt,
              style: Theme.of(
                context,
              ).textTheme.bodyMedium!.copyWith(color: context.kd.textSecondary),
            ),
            const SizedBox(height: KdTokens.s16),
            KdSidePicker(
              value: kdSideOf(screen.side),
              labels: sideLabels(l),
              centerLabel: l.secondSideMain,
              width: 264,
              onChanged: (side) => Navigator.pop(context, side),
            ),
            const SizedBox(height: KdTokens.s8),
          ],
        ),
      ),
    );
    if (picked == null || picked == kdSideOf(screen.side)) return;
    try {
      await screen.setSide(secondSideOf(picked));
    } on Object {
      if (context.mounted) showKdToast(context, l.secondSessionToggleFailed, tone: KdTone.danger);
    }
  }
}
