import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/mobile_prefs.dart' show TouchMode;

/// Explains how a session ended and offers to connect again, or the way back.
class EndedOverlay extends StatelessWidget {
  const EndedOverlay({
    super.key,
    required this.reason,
    required this.peerName,
    required this.onBack,
    this.closedBy,
    this.onReconnect,
  });

  final String? reason;

  /// The other controller that ended the session, for that reason.
  final String? closedBy;
  final String peerName;
  final VoidCallback onBack;

  /// Connects to the same device again; null when there is no way to.
  final VoidCallback? onReconnect;

  /// Not when the other side or a rule cut the session on purpose: asking
  /// again at once would only push at them.
  bool get _offersReconnect => switch (reason) {
    KdErrorCode.disconnectedByHost || KdErrorCode.endedByPolicy => false,
    _ => onReconnect != null,
  };

  String _text(AppLocalizations l) => switch (reason) {
    'local' => l.sessionEndedLocal,
    'remote' => l.sessionEndedRemote,
    KdErrorCode.offline => l.sessionEndedOffline,
    KdErrorCode.notFound => l.sessionEndedNotFound,
    KdErrorCode.wrongPassword => l.sessionEndedWrongPassword,
    KdErrorCode.rejected => l.sessionEndedRejected,
    KdErrorCode.timeout => l.sessionEndedTimeout,
    KdErrorCode.peerKeyChanged => l.sessionEndedPeerKeyChanged,
    KdErrorCode.serverKeyMismatch => l.sessionEndedServerKeyMismatch,
    KdErrorCode.rateLimited => l.sessionEndedRateLimited,
    KdErrorCode.network => l.sessionEndedNetwork,
    KdErrorCode.permissionDenied => l.sessionEndedPermissionDenied,
    'video_decode' => l.sessionEndedVideoDecode,
    KdErrorCode.disconnectedByHost => l.sessionEndedDisconnectedByHost,
    KdErrorCode.disconnectedByParticipant => l.sessionEndedByParticipant(
      closedBy == null || closedBy!.isEmpty ? l.collabUnnamed : closedBy!,
    ),
    KdErrorCode.hostShutdown => l.sessionEndedHostShutdown,
    KdErrorCode.connectionLost => l.sessionEndedConnectionLost,
    KdErrorCode.peerSessionLost => l.sessionEndedPeerSessionLost,
    KdErrorCode.endedByPolicy => l.sessionEndedByPolicy,
    KdErrorCode.windowsSessionEnded => l.sessionEndedWindowsSession,
    _ => l.sessionEndedUnknown,
  };

  /// What to do next, for the endings the other side chose.
  String? _hint(AppLocalizations l) => switch (reason) {
    KdErrorCode.disconnectedByHost => l.sessionEndedDisconnectedByHostHint,
    KdErrorCode.disconnectedByParticipant => l.sessionEndedByParticipantHint,
    KdErrorCode.hostShutdown => l.sessionEndedHostShutdownHint,
    KdErrorCode.endedByPolicy => l.sessionEndedByPolicyHint,
    KdErrorCode.windowsSessionEnded => l.sessionEndedWindowsSessionHint,
    _ => null,
  };

  IconData get _icon => switch (reason) {
    KdErrorCode.disconnectedByHost ||
    KdErrorCode.disconnectedByParticipant => Icons.person_off_outlined,
    KdErrorCode.hostShutdown => Icons.power_settings_new_rounded,
    KdErrorCode.endedByPolicy => Icons.policy_outlined,
    KdErrorCode.windowsSessionEnded => Icons.person_off_outlined,
    _ => Icons.link_off_rounded,
  };

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final back = OutlinedButton(onPressed: onBack, child: Text(l.sessionEndedBack));
    final reconnect = FilledButton(onPressed: onReconnect, child: Text(l.sessionReconnect));
    return ColoredBox(
      color: t.scrim,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(KdTokens.s24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: KdCard(
              color: t.surfaceRaised,
              padding: const EdgeInsets.all(KdTokens.s24),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Icon(_icon, size: 32, color: t.textSecondary),
                    const SizedBox(height: KdTokens.s12),
                    Text(
                      l.sessionEndedTitle,
                      textAlign: TextAlign.center,
                      style: text.titleLarge!.copyWith(color: t.textPrimary),
                    ),
                    const SizedBox(height: KdTokens.s8),
                    Text(
                      '$peerName\n${_text(l)}',
                      textAlign: TextAlign.center,
                      style: text.bodyMedium!.copyWith(color: t.textSecondary),
                    ),
                    if (_hint(l) case final hint?) ...[
                      const SizedBox(height: KdTokens.s8),
                      Text(
                        hint,
                        textAlign: TextAlign.center,
                        style: text.bodySmall!.copyWith(color: t.textTertiary),
                      ),
                    ],
                    const SizedBox(height: KdTokens.s20),
                    if (!_offersReconnect)
                      FilledButton(onPressed: onBack, child: Text(l.sessionEndedBack))
                    else if (MediaQuery.sizeOf(context).height < 480)
                      // A phone on its side has no room for one below the other.
                      Row(
                        children: [
                          Expanded(child: back),
                          const SizedBox(width: KdTokens.s12),
                          Expanded(child: reconnect),
                        ],
                      )
                    else ...[
                      reconnect,
                      const SizedBox(height: KdTokens.s8),
                      back,
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Dims the picture while nothing arrives from the other side, and says it
/// recovers by itself. Touches pass through it, but are not sent meanwhile.
class LinkDownOverlay extends StatelessWidget {
  const LinkDownOverlay({super.key, required this.status});

  final LinkStatus status;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final attempt = status.attempt;
    final message = status.health == LinkHealth.reconnecting
        ? (attempt == null ? l.sessionLinkReconnecting : l.sessionLinkReconnectingAttempt(attempt))
        : l.sessionLinkStalled;
    return IgnorePointer(
      child: Stack(
        key: const ValueKey('session-link-overlay'),
        fit: StackFit.expand,
        children: [
          ColoredBox(color: t.scrim),
          Center(
            child: Padding(
              padding: const EdgeInsets.all(KdTokens.s24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: Semantics(
                  liveRegion: true,
                  label: message,
                  child: KdCard(
                    color: t.surfaceRaised,
                    padding: const EdgeInsets.all(KdTokens.s20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Center(
                          child: SizedBox(
                            width: 28,
                            height: 28,
                            child: CircularProgressIndicator(strokeWidth: 3),
                          ),
                        ),
                        const SizedBox(height: KdTokens.s12),
                        Text(
                          message,
                          textAlign: TextAlign.center,
                          style: text.titleMedium!.copyWith(color: t.textPrimary),
                        ),
                        const SizedBox(height: KdTokens.s4),
                        Text(
                          l.sessionLinkWillResume,
                          textAlign: TextAlign.center,
                          style: text.bodySmall!.copyWith(color: t.textSecondary),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Covers the picture while the other computer restarts and the session waits
/// for it to come back.
class RestartWaitOverlay extends StatelessWidget {
  const RestartWaitOverlay({super.key, required this.onCancel});

  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) => _WaitOverlay(
    title: context.l10n.sessionAssistWaitingTitle,
    body: context.l10n.sessionAssistWaitingBody,
    onCancel: onCancel,
  );
}

/// Covers the picture while a lost session is opened again by itself.
class RestoringOverlay extends StatelessWidget {
  const RestoringOverlay({super.key, required this.onCancel});

  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) => _WaitOverlay(
    title: context.l10n.sessionRestoring,
    body: context.l10n.sessionLinkWillResume,
    onCancel: onCancel,
  );
}

/// The barrier absorbs touches so that nothing reaches the frozen picture
/// underneath.
class _WaitOverlay extends StatelessWidget {
  const _WaitOverlay({required this.title, required this.body, required this.onCancel});

  final String title;
  final String body;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Stack(
      fit: StackFit.expand,
      children: [
        ModalBarrier(color: t.scrim, dismissible: false),
        Center(
          child: Padding(
            padding: const EdgeInsets.all(KdTokens.s24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Semantics(
                liveRegion: true,
                child: KdCard(
                  color: t.surfaceRaised,
                  padding: const EdgeInsets.all(KdTokens.s24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Center(
                        child: SizedBox(
                          width: 32,
                          height: 32,
                          child: CircularProgressIndicator(strokeWidth: 3),
                        ),
                      ),
                      const SizedBox(height: KdTokens.s16),
                      Text(
                        title,
                        textAlign: TextAlign.center,
                        style: text.titleMedium!.copyWith(color: t.textPrimary),
                      ),
                      const SizedBox(height: KdTokens.s8),
                      Text(
                        body,
                        textAlign: TextAlign.center,
                        style: text.bodyMedium!.copyWith(color: t.textSecondary),
                      ),
                      const SizedBox(height: KdTokens.s20),
                      OutlinedButton(
                        onPressed: onCancel,
                        child: Text(l.sessionAssistWaitingCancel),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Hint on how to use the touch surface, shown once per run of the app. With
/// [changed] (the first time ever after the gestures changed) it also says what
/// is different from before.
class CoachCard extends StatelessWidget {
  const CoachCard({
    super.key,
    required this.mode,
    required this.onMore,
    required this.onDismiss,
    this.changed = false,
  });

  /// The touch mode in use: the hint says what its gestures do.
  final TouchMode mode;
  final bool changed;
  final VoidCallback onMore;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final touchpad = mode == TouchMode.touchpad;
    final showChanges = changed && touchpad;
    Widget change(String line) => Padding(
      padding: const EdgeInsets.only(top: KdTokens.s8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2, right: KdTokens.s8),
            child: Icon(Icons.swap_horiz_rounded, size: 18, color: t.warning),
          ),
          Expanded(
            child: Text(line, style: text.bodyMedium!.copyWith(color: t.textPrimary)),
          ),
        ],
      ),
    );
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 420,
          // Landscape leaves little height: the card scrolls rather than overflows.
          maxHeight: math.max(160, MediaQuery.sizeOf(context).height - 120),
        ),
        child: Material(
          color: t.surfaceRaised,
          elevation: 8,
          shadowColor: Colors.black54,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(KdTokens.rCard),
            side: BorderSide(color: t.outline),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              KdTokens.s16,
              KdTokens.s12,
              KdTokens.s8,
              KdTokens.s8,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Flexible(
                  child: SingleChildScrollView(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 2, right: KdTokens.s12),
                          child: Icon(Icons.touch_app_outlined, color: t.accent),
                        ),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (showChanges) ...[
                                Text(
                                  l.sessionCoachChangedTitle,
                                  style: text.titleSmall!.copyWith(color: t.textPrimary),
                                ),
                                const SizedBox(height: KdTokens.s4),
                              ],
                              Text(
                                touchpad ? l.sessionCoachBodyTouchpad : l.sessionCoachBodyDirect,
                                style: text.bodyMedium!.copyWith(color: t.textPrimary),
                              ),
                              if (showChanges) ...[
                                change(l.sessionCoachChangedSlide),
                                change(l.sessionCoachChangedTwoTap),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    children: [
                      TextButton(onPressed: onMore, child: Text(l.sessionCoachMore)),
                      TextButton(onPressed: onDismiss, child: Text(l.sessionCoachGotIt)),
                    ],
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
