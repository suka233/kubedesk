import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/second_clock.dart';
import 'session_loading.dart';
import 'session_status.dart';

/// What is shown over the picture while the session is not connected, or has
/// no picture yet, and after it ended: with [loading] the loading screen that
/// covers the whole picture, without it a small progress card. Renders nothing
/// for a connected session with a picture.
class SessionStateOverlay extends StatelessWidget {
  const SessionStateOverlay({
    super.key,
    required this.state,
    required this.peerName,
    required this.hasPicture,
    this.loading,
    this.onCloseTab,
    this.onReconnect,
    this.restartRequested = false,
  });

  final SessionState state;
  final String peerName;

  /// Whether a first picture was received.
  final bool hasPicture;

  /// Shows the progress as the loading screen, with these details; null shows
  /// it as a card.
  final SessionLoadOptions? loading;

  /// Shown on the "ended" card; null hides the button.
  final VoidCallback? onCloseTab;

  /// Connect to the same device again; null hides the button. Not offered
  /// after the user ended the session themselves.
  final VoidCallback? onReconnect;

  /// A restart with automatic reconnection was in progress: a timeout then
  /// means the other computer did not come back.
  final bool restartRequested;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final loading = this.loading;
    if (loading != null && state.kind != SessionStateKind.closed) {
      // Also while there is nothing to show: the screen takes its leave softly
      // once the picture is there.
      return SessionLoadingLayer(
        key: loading.key,
        progress: SessionLoadProgress.of(
          state,
          hasPicture: hasPicture,
          reconnecting: loading.reconnecting,
          approvalSeen: loading.approvalSeen,
        ),
        peerName: peerName,
        onCancel: loading.onCancel,
      );
    }
    final String? progress = switch (state.kind) {
      SessionStateKind.connecting => l.sessionConnecting(peerName),
      SessionStateKind.authenticating => l.sessionAuthenticating,
      SessionStateKind.waitingApproval => l.sessionWaitingApproval(peerName),
      SessionStateKind.connected => hasPicture ? null : l.sessionWaitingPicture,
      SessionStateKind.closed => null,
    };
    if (state.kind == SessionStateKind.closed) {
      // The last picture stays visible but dimmed.
      return Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(color: context.kd.scrim),
          _EndedCard(
            reason: state.closeReason,
            closedBy: state.closedBy,
            restartTimedOut: restartRequested && state.closeReason == KdErrorCode.timeout,
            onCloseTab: onCloseTab,
            onReconnect: sessionCloseOffersReconnect(state.closeReason) ? onReconnect : null,
          ),
        ],
      );
    }
    if (progress == null) return const SizedBox.shrink();
    // Progress cards are informational: pointer events pass through them.
    return IgnorePointer(
      child: _ProgressCard(
        message: progress,
        hint: state.kind == SessionStateKind.waitingApproval ? l.sessionWaitingApprovalHint : null,
      ),
    );
  }
}

/// Says that nothing arrives from the other side, for as long as the link is
/// stalled or reconnecting. A stalled link dims the picture under a card; one
/// that is being restored gets the loading screen. It goes away by itself once
/// the link is good again.
class SessionLinkOverlay extends StatelessWidget {
  const SessionLinkOverlay({
    super.key,
    required this.status,
    required this.peerName,
    this.onCancel,
  });

  final LinkStatus status;
  final String peerName;

  /// Gives up on the session while the link is being restored; null hides it.
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final reconnecting = status.health == LinkHealth.reconnecting;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (status.health == LinkHealth.stalled) _stalledCard(context),
        SessionLoadingLayer(
          key: const ValueKey('session-link-loading'),
          progress: reconnecting
              ? SessionLoadProgress(
                  stage: SessionLoadStage.link,
                  reconnecting: true,
                  attempt: status.attempt,
                )
              : null,
          peerName: peerName,
          onCancel: onCancel,
        ),
      ],
    );
  }

  Widget _stalledCard(BuildContext context) {
    final l = context.l10n;
    final since = status.since;
    return IgnorePointer(
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: KdTokens.medium,
        builder: (context, opacity, child) => Opacity(opacity: opacity, child: child),
        child: Stack(
          key: const ValueKey('session-link-overlay'),
          fit: StackFit.expand,
          children: [
            ColoredBox(color: context.kd.scrim),
            SecondTicker(
              builder: (context, now) {
                final silent = since == null ? 0 : now.difference(since).inSeconds;
                return _ProgressCard(
                  message: l.sessionLinkStalled,
                  hint: silent >= 1 ? l.sessionLinkSilentFor(silent) : l.sessionLinkWillResume,
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// Card over the picture while the other computer restarts and the session
/// waits for it. It blocks the picture underneath; Cancel ends the session.
class SessionRestartOverlay extends StatelessWidget {
  const SessionRestartOverlay({super.key, required this.onCancel});

  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Stack(
      fit: StackFit.expand,
      children: [
        AbsorbPointer(child: ColoredBox(color: t.scrim)),
        Semantics(
          liveRegion: true,
          label: l.sessionAssistRestartWaiting,
          child: _CardShell(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  width: 28,
                  height: 28,
                  child: CircularProgressIndicator(strokeWidth: 3),
                ),
                const SizedBox(height: KdTokens.s16),
                Text(
                  l.sessionAssistRestartWaiting,
                  style: text.titleMedium,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 6),
                Text(
                  l.sessionAssistRestartWaitingHint,
                  style: text.bodyMedium!.copyWith(color: t.textSecondary),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: KdTokens.s20),
                OutlinedButton(onPressed: onCancel, child: Text(l.sessionAssistRestartCancel)),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _CardShell extends StatelessWidget {
  const _CardShell({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 380),
        margin: const EdgeInsets.all(KdTokens.s24),
        padding: const EdgeInsets.all(KdTokens.s24),
        decoration: BoxDecoration(
          color: t.surfaceRaised,
          borderRadius: BorderRadius.circular(KdTokens.rCard),
          border: Border.all(color: t.outline),
        ),
        child: child,
      ),
    );
  }
}

class _ProgressCard extends StatelessWidget {
  const _ProgressCard({required this.message, this.hint});

  final String message;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Semantics(
      liveRegion: true,
      label: message,
      child: _CardShell(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(strokeWidth: 3),
            ),
            const SizedBox(height: KdTokens.s16),
            Text(message, style: text.titleMedium, textAlign: TextAlign.center),
            if (hint != null) ...[
              const SizedBox(height: 6),
              Text(
                hint!,
                style: text.bodyMedium!.copyWith(color: t.textSecondary),
                textAlign: TextAlign.center,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _EndedCard extends StatelessWidget {
  const _EndedCard({
    required this.reason,
    this.closedBy,
    this.restartTimedOut = false,
    this.onCloseTab,
    this.onReconnect,
  });

  final String? reason;
  final String? closedBy;
  final bool restartTimedOut;
  final VoidCallback? onCloseTab;
  final VoidCallback? onReconnect;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final tone = sessionCloseTone(reason);
    final hint = restartTimedOut ? null : sessionCloseHint(l, reason);
    return Semantics(
      liveRegion: true,
      child: _CardShell(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: tone.background(t),
                borderRadius: BorderRadius.circular(KdTokens.rCard),
              ),
              child: Icon(sessionCloseIcon(reason), color: tone.foreground(t)),
            ),
            const SizedBox(height: KdTokens.s16),
            Text(l.sessionEndedTitle, style: text.titleMedium),
            const SizedBox(height: 6),
            Text(
              restartTimedOut
                  ? l.sessionAssistRestartTimedOut
                  : sessionCloseMessage(l, reason, by: closedBy),
              style: text.bodyMedium!.copyWith(color: t.textSecondary),
              textAlign: TextAlign.center,
            ),
            if (hint != null) ...[
              const SizedBox(height: 4),
              Text(
                hint,
                style: text.bodySmall!.copyWith(color: t.textTertiary),
                textAlign: TextAlign.center,
              ),
            ],
            if (onReconnect != null || onCloseTab != null) ...[
              const SizedBox(height: KdTokens.s20),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: KdTokens.s8,
                runSpacing: KdTokens.s8,
                children: [
                  if (onReconnect != null)
                    FilledButton.icon(
                      autofocus: true,
                      onPressed: onReconnect,
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: Text(l.sessionReconnect),
                    ),
                  if (onCloseTab != null)
                    onReconnect != null
                        ? OutlinedButton(onPressed: onCloseTab, child: Text(l.sessionCloseTab))
                        : FilledButton(onPressed: onCloseTab, child: Text(l.sessionCloseTab)),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
