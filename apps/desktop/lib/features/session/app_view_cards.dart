import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../collaboration/participant_style.dart';
import 'app_view_picker.dart';
import 'app_view_text.dart';
import 'session_app_view.dart';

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
            hint: l.appViewOpeningToolbarHint,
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
    this.hint,
    this.badge,
    this.badgeTone = KdTone.neutral,
    this.progress = false,
    this.actions = const [],
  });

  final Widget icon;
  final String title;
  final String body;

  /// A line of smaller print under the body: something to know for later.
  final String? hint;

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
                if (hint != null) ...[
                  const SizedBox(height: KdTokens.s12),
                  Text(
                    hint!,
                    key: const ValueKey('app-view-opening-toolbar-hint'),
                    style: text.bodySmall!.copyWith(color: t.textTertiary),
                    textAlign: TextAlign.center,
                  ),
                ],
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

/// What the window of a remote app says over the bottom right corner of the
/// picture, where it hides the least of the app: the reminders of the other
/// computer, and that the picture is following a new window size. One of each at
/// most, the reminder on top.
///
/// A reminder is as loud as what it is about: a click that went nowhere is a
/// small note that does not take the pointer; another app in front, so that keys
/// do not arrive, is a card with the way out; a window of the system that the
/// picture cannot show, which waits for the person, is a card with a frame in
/// the colour of warnings and the way out as the main button.
class AppViewToasts extends StatelessWidget {
  const AppViewToasts({
    super.key,
    required this.notice,
    required this.resizing,
    required this.onFullDesktop,
    required this.onDismiss,
  });

  final AppViewNotice? notice;

  /// The picture is following a new window size.
  final bool resizing;
  final VoidCallback onFullDesktop;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final shown = notice;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        AnimatedSwitcher(
          duration: KdTokens.medium,
          switchInCurve: KdTokens.curve,
          layoutBuilder: (current, previous) => Stack(
            alignment: Alignment.bottomRight,
            children: [...previous, ?current],
          ),
          transitionBuilder: (child, animation) => FadeTransition(
            opacity: animation,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, 0.25),
                end: Offset.zero,
              ).animate(animation),
              child: child,
            ),
          ),
          child: switch (shown?.kind) {
            null => const SizedBox.shrink(key: ValueKey('no-app-view-notice')),
            AppViewNoticeKind.inputBlocked => IgnorePointer(
              key: ValueKey('app-view-light-${shown!.seq}'),
              child: AppViewLightNote(notice: shown),
            ),
            final kind => AppViewNoticeCard(
              key: ValueKey('app-view-notice-${shown!.seq}'),
              notice: shown,
              severe: kind == AppViewNoticeKind.systemWindow,
              onFullDesktop: onFullDesktop,
              onDismiss: onDismiss,
            ),
          },
        ),
        if (resizing)
          const Padding(
            padding: EdgeInsets.only(top: KdTokens.s8),
            child: IgnorePointer(child: AppViewResizingNote(key: ValueKey('app-view-resizing'))),
          ),
      ],
    );
  }
}

/// The reminder that asks for an answer: something else has the keyboard, or a
/// window of the system hides what the app shows. It says it in a sentence, and
/// has the way out (the full desktop) and a way to put it away. [severe] is for a
/// window of the system, which waits for the person: the card is framed in the
/// colour of warnings and the way out is the main button.
class AppViewNoticeCard extends StatelessWidget {
  const AppViewNoticeCard({
    super.key,
    required this.notice,
    required this.onFullDesktop,
    required this.onDismiss,
    this.severe = false,
  });

  final AppViewNotice notice;
  final VoidCallback onFullDesktop;
  final VoidCallback onDismiss;
  final bool severe;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = appViewNoticeText(l, notice);
    final textTheme = Theme.of(context).textTheme;
    final action = severe
        ? FilledButton(
            key: const ValueKey('app-view-notice-full-desktop'),
            style: FilledButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              textStyle: textTheme.labelLarge!.copyWith(fontWeight: FontWeight.w600),
            ),
            onPressed: onFullDesktop,
            child: Text(l.appViewFullDesktopAction),
          )
        : TextButton(
            key: const ValueKey('app-view-notice-full-desktop'),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              // The words stand where the sentence above them does.
              padding: const EdgeInsets.symmetric(vertical: 6),
              minimumSize: const Size(0, 30),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              alignment: AlignmentDirectional.centerStart,
              textStyle: textTheme.labelLarge!.copyWith(fontWeight: FontWeight.w600),
            ),
            onPressed: onFullDesktop,
            child: Text(l.appViewFullDesktopAction),
          );
    return Semantics(
      container: true,
      liveRegion: true,
      label: text,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Container(
          key: ValueKey(severe ? 'app-view-notice-severe' : 'app-view-notice-medium'),
          padding: const EdgeInsetsDirectional.fromSTEB(12, 10, 4, 10),
          decoration: BoxDecoration(
            color: severe
                ? Color.alphaBlend(
                    t.warning.withValues(alpha: t.isDark ? 0.16 : 0.10),
                    t.surfaceRaised,
                  )
                : t.surfaceRaised.withValues(alpha: 0.97),
            borderRadius: BorderRadius.circular(KdTokens.rCard),
            border: Border.all(
              color: t.warning.withValues(alpha: severe ? 0.9 : 0.4),
              width: severe ? 1.5 : 1,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: t.isDark ? 0.55 : (severe ? 0.22 : 0.16)),
                blurRadius: severe ? 22 : 14,
                offset: Offset(0, severe ? 8 : 4),
              ),
            ],
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: severe
                    ? Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(color: t.warningSoft, shape: BoxShape.circle),
                        child: Icon(Icons.priority_high_rounded, size: 18, color: t.warning),
                      )
                    : Padding(
                        padding: const EdgeInsets.only(left: 2, top: 2),
                        child: Icon(Icons.keyboard_alt_outlined, size: 20, color: t.warning),
                      ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        text,
                        key: const ValueKey('app-view-notice-text'),
                        maxLines: 4,
                        overflow: TextOverflow.ellipsis,
                        style: severe
                            ? textTheme.labelLarge!.copyWith(fontWeight: FontWeight.w600)
                            : textTheme.labelLarge,
                      ),
                    ),
                    SizedBox(height: severe ? 10 : 0),
                    Align(alignment: AlignmentDirectional.centerStart, child: action),
                  ],
                ),
              ),
              KdIconButton(
                key: const ValueKey('app-view-notice-dismiss'),
                icon: Icons.close_rounded,
                tooltip: l.actionClose,
                size: 28,
                iconSize: 16,
                onPressed: onDismiss,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The light reminder: a click went nowhere. A small note that says so, and who
/// took the click where the other computer knows.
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
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: t.surfaceRaised.withValues(alpha: 0.94),
            borderRadius: BorderRadius.circular(99),
            border: Border.all(color: t.outline),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: t.isDark ? 0.45 : 0.12),
                blurRadius: 10,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.ads_click_rounded, size: 15, color: t.textTertiary),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  text,
                  key: const ValueKey('app-view-light-text'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelMedium!.copyWith(color: t.textSecondary),
                ),
              ),
            ],
          ),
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
