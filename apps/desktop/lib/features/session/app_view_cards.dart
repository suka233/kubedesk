import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../collaboration/participant_style.dart';
import 'app_view_picker.dart';
import 'app_view_text.dart';
import 'session_app_view.dart';
import 'session_notice.dart';

/// What stands in the place of the picture while the remote app is not on: it is
/// being opened, it could not be, or it ended. A card on the dark backdrop of
/// the picture, like the cards of the session.
class AppViewStateCard extends StatelessWidget {
  const AppViewStateCard({
    super.key,
    required this.appView,
    required this.peerName,
    required this.onClose,
  });

  final SessionAppView appView;
  final String peerName;

  /// Closes the window.
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final launch = appView.launch;
    final name = appView.appName ?? launch?.name ?? '';
    return ColoredBox(
      color: t.videoBackdrop,
      child: switch (appView.phase) {
        AppViewPhase.failed => _Card(
          key: const ValueKey('app-view-failed'),
          icon: AppViewIcon(icon: launch?.icon, name: name, size: 52),
          badge: Icons.error_outline_rounded,
          badgeTone: KdTone.danger,
          title: l.appViewStartFailed(name),
          body: appViewReasonText(l, appView.failureCode),
          actions: [
            FilledButton(
              key: const ValueKey('app-view-retry'),
              autofocus: true,
              onPressed: appView.retry,
              child: Text(l.appViewRetry),
            ),
            OutlinedButton(
              key: const ValueKey('app-view-close-window'),
              onPressed: onClose,
              child: Text(l.appViewCloseWindow),
            ),
          ],
        ),
        AppViewPhase.ended => _endedCard(context, l, name, launch),
        AppViewPhase.idle => const SizedBox.expand(),
        _ => IgnorePointer(
          child: _Card(
            key: const ValueKey('app-view-opening'),
            icon: AppViewIcon(icon: launch?.icon, name: name, size: 52),
            title: (launch?.takeOver ?? false)
                ? l.appViewOpeningTakeOver(name)
                : l.appViewOpening(name, peerName),
            body: l.appViewOpeningHint,
            progress: true,
          ),
        ),
      },
    );
  }

  Widget _endedCard(BuildContext context, AppLocalizations l, String name, AppViewLaunch? launch) {
    final end = appView.end;
    final person = appView.participantOf(end?.byId);
    final who = person == null ? null : participantName(l, person);
    final taken = end?.reason == AppViewEndReason.takenOver;
    return _Card(
      key: const ValueKey('app-view-ended'),
      icon: AppViewIcon(icon: launch?.icon, name: name, size: 52),
      badge: taken ? Icons.swap_horiz_rounded : Icons.logout_rounded,
      badgeTone: end?.reason == AppViewEndReason.failed ? KdTone.danger : KdTone.warning,
      title: end == null ? l.appViewEndedHost : appViewEndText(l, end, who: who),
      body: end?.reason == AppViewEndReason.appExited
          ? l.appViewEndedBodyExited
          : l.appViewEndedBody,
      actions: [
        FilledButton(
          key: const ValueKey('app-view-reopen'),
          autofocus: true,
          onPressed: appView.retry,
          child: Text(l.appViewReopen),
        ),
        OutlinedButton(
          key: const ValueKey('app-view-close-window'),
          onPressed: onClose,
          child: Text(l.appViewCloseWindow),
        ),
      ],
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({
    super.key,
    required this.icon,
    required this.title,
    required this.body,
    this.badge,
    this.badgeTone = KdTone.neutral,
    this.progress = false,
    this.actions = const [],
  });

  final Widget icon;
  final String title;
  final String body;

  /// A small mark over the app's picture that says what became of it.
  final IconData? badge;
  final KdTone badgeTone;

  /// The other computer is working: a spinner under the text.
  final bool progress;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      liveRegion: true,
      label: title,
      child: Center(
        child: SingleChildScrollView(
          child: Container(
            constraints: const BoxConstraints(maxWidth: 400),
            margin: const EdgeInsets.all(KdTokens.s24),
            padding: const EdgeInsets.fromLTRB(
              KdTokens.s24,
              KdTokens.s24,
              KdTokens.s24,
              KdTokens.s20,
            ),
            decoration: BoxDecoration(
              color: t.surfaceRaised,
              borderRadius: BorderRadius.circular(KdTokens.rCard),
              border: Border.all(color: t.outline),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    icon,
                    if (badge != null)
                      Positioned(
                        right: -6,
                        bottom: -6,
                        child: Container(
                          padding: const EdgeInsets.all(3),
                          decoration: BoxDecoration(
                            color: badgeTone.background(t),
                            shape: BoxShape.circle,
                            border: Border.all(color: t.surfaceRaised, width: 2),
                          ),
                          child: Icon(badge, size: 15, color: badgeTone.foreground(t)),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: KdTokens.s16),
                Text(title, style: text.titleMedium, textAlign: TextAlign.center),
                const SizedBox(height: 6),
                Text(
                  body,
                  style: text.bodyMedium!.copyWith(color: t.textSecondary),
                  textAlign: TextAlign.center,
                ),
                if (progress) ...[
                  const SizedBox(height: KdTokens.s16),
                  const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2.6),
                  ),
                ],
                if (actions.isNotEmpty) ...[
                  const SizedBox(height: KdTokens.s20),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: KdTokens.s8,
                    runSpacing: KdTokens.s8,
                    children: actions,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The reminder of the other computer that something else has the keyboard or
/// that a window of the system hides what the app shows: a card under the
/// toolbar, with the way out (the full desktop). It goes by itself after a
/// while, or when it is put away.
class AppViewNoticeCard extends StatelessWidget {
  const AppViewNoticeCard({
    super.key,
    required this.notice,
    required this.onFullDesktop,
    required this.onDismiss,
  });

  final AppViewNotice notice;
  final VoidCallback onFullDesktop;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = appViewNoticeText(l, notice);
    return Semantics(
      container: true,
      liveRegion: true,
      label: text,
      child: SessionNoticeCard(
        tone: KdTone.warning,
        maxWidth: 560,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.warning_amber_rounded, size: 20, color: t.warning),
            const SizedBox(width: 10),
            Flexible(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text(
                  text,
                  key: const ValueKey('app-view-notice-text'),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelLarge,
                ),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.tonal(
              key: const ValueKey('app-view-notice-full-desktop'),
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                backgroundColor: t.warning.withValues(alpha: 0.16),
                foregroundColor: t.textPrimary,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                textStyle: Theme.of(
                  context,
                ).textTheme.labelLarge!.copyWith(fontWeight: FontWeight.w600),
              ),
              onPressed: onFullDesktop,
              child: Text(l.appViewFullDesktopAction),
            ),
            KdIconButton(
              key: const ValueKey('app-view-notice-dismiss'),
              icon: Icons.close_rounded,
              tooltip: l.actionClose,
              onPressed: onDismiss,
            ),
          ],
        ),
      ),
    );
  }
}

/// The light reminder: a click went nowhere. A small pill at the bottom of the
/// picture that does not take the pointer.
class AppViewLightNote extends StatelessWidget {
  const AppViewLightNote({super.key, required this.notice});

  final AppViewNotice notice;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = appViewNoticeText(context.l10n, notice);
    return Semantics(
      liveRegion: true,
      label: text,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: t.surfaceRaised.withValues(alpha: 0.96),
          borderRadius: BorderRadius.circular(99),
          border: Border.all(color: t.outline),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: t.isDark ? 0.5 : 0.16),
              blurRadius: 14,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.ads_click_rounded, size: 16, color: t.textSecondary),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                text,
                key: const ValueKey('app-view-light-text'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelLarge,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A small label over the picture while the other computer follows a new window
/// size: the picture is the old one, scaled, until the new one is there.
class AppViewResizingNote extends StatelessWidget {
  const AppViewResizingNote({super.key});

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final label = context.l10n.appViewResizing;
    return Semantics(
      liveRegion: true,
      label: label,
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 6, 12, 6),
        decoration: BoxDecoration(
          color: t.surfaceRaised.withValues(alpha: 0.92),
          borderRadius: BorderRadius.circular(99),
          border: Border.all(color: t.outline),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(width: 8),
            Text(
              label,
              style: Theme.of(context).textTheme.labelMedium!.copyWith(color: t.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}
