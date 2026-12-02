import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';

/// The administrator-mode request of one session, as the toolbar and the notice
/// under it see it.
///
/// A request that is waiting, being carried out or reconnecting is told for as
/// long as it lasts. How it ended (declined, failed, done) is told for a while
/// and can be dismissed; a session that already is in administrator mode says
/// so once, and keeps a badge.
class ElevationLive extends ChangeNotifier {
  ElevationLive(this.access) : _state = access.elevationState {
    _sub = access.elevationChanges.listen(_onState);
    _arm();
  }

  /// A session that has a request to make, or null when it cannot have one.
  static ElevationLive? of(RemoteSession session) {
    final value = session;
    if (value is SessionElevationAccess) return ElevationLive(value as SessionElevationAccess);
    return null;
  }

  /// How long a finished request stays in the notice.
  static const Duration doneNotice = Duration(seconds: 5);

  /// How long a declined or failed request stays in the notice.
  static const Duration problemNotice = Duration(seconds: 12);

  final SessionElevationAccess access;
  late final StreamSubscription<ElevationState> _sub;
  ElevationState _state;
  bool _noticeShown = false;
  Timer? _timer;

  ElevationState get state => _state;

  /// The other computer can switch to administrator mode at all. Otherwise
  /// there is nothing to offer, not even a greyed-out entry.
  bool get supported => _state.phase != ElevationPhase.unavailable;

  /// A request can be made right now.
  bool get canRequest => access.canRequestElevation;

  /// A request is on its way: waiting for approval, carried out, or reconnecting.
  bool get busy => switch (_state.phase) {
    ElevationPhase.waitingApproval ||
    ElevationPhase.elevating ||
    ElevationPhase.reconnecting => true,
    _ => false,
  };

  bool get administrator => _state.administrator;

  /// The notice under the toolbar is up.
  bool get noticeShown => _noticeShown;

  /// Asks the other side. A request that cannot be made throws the bridge's
  /// error; how an accepted one goes is told through [state].
  Future<void> request() => access.requestElevation();

  void dismiss() {
    _timer?.cancel();
    if (!_noticeShown) return;
    _noticeShown = false;
    notifyListeners();
  }

  void _onState(ElevationState next) {
    _state = next;
    _arm();
    notifyListeners();
  }

  void _arm() {
    _timer?.cancel();
    final after = switch (_state.phase) {
      ElevationPhase.unavailable || ElevationPhase.available => null,
      ElevationPhase.waitingApproval ||
      ElevationPhase.elevating ||
      ElevationPhase.reconnecting => Duration.zero,
      ElevationPhase.administrator => doneNotice,
      ElevationPhase.rejected || ElevationPhase.failed => problemNotice,
    };
    _noticeShown = after != null;
    if (after != null && after > Duration.zero) {
      _timer = Timer(after, () {
        _noticeShown = false;
        notifyListeners();
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    unawaited(_sub.cancel());
    super.dispose();
  }
}

/// What a failed request says, in words for the person who asked.
String elevationFailureText(AppLocalizations l, String? reason) => switch (reason) {
  'consent_timeout' => l.sessionElevateFailedConsent,
  'uac_cancelled' => l.sessionElevateFailedUacCancelled,
  'uac_timeout' => l.sessionElevateFailedUacTimeout,
  'launcher_changed' => l.sessionElevateFailedLauncher,
  'service_start_failed' => l.sessionElevateFailedService,
  'host_state_changed' => l.sessionElevateFailedHostState,
  _ => l.sessionElevateFailed,
};

/// The entry of the "more" menu that asks the other side for administrator
/// permission. It is greyed out while a request runs or the session is not
/// allowed to make one; it is not built at all where there is nothing to ask.
class ElevationMenuEntry extends StatelessWidget {
  const ElevationMenuEntry({
    super.key,
    required this.live,
    required this.inputAllowed,
    required this.onRequest,
  });

  final ElevationLive live;

  /// The session may send keyboard and mouse input, which asking needs.
  final bool inputAllowed;
  final VoidCallback onRequest;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ListenableBuilder(
      listenable: live,
      builder: (context, _) {
        final enabled = live.canRequest && !live.busy && !live.administrator;
        final entry = MenuItemButton(
          leadingIcon: const Icon(Icons.admin_panel_settings_outlined),
          onPressed: enabled ? onRequest : null,
          child: Text(l.sessionElevateEntry),
        );
        final why = switch ((live.busy, live.administrator, inputAllowed)) {
          (true, _, _) => l.sessionElevateEntryBusy,
          (_, true, _) => l.sessionElevateOn,
          (_, _, false) => l.sessionAssistNotAllowed,
          _ => null,
        };
        return enabled || why == null ? entry : Tooltip(message: why, child: entry);
      },
    );
  }
}

/// The notice under the toolbar that tells how the request goes. A light card
/// over the picture, never a dialog: the session stays in use meanwhile.
class ElevationNotice extends StatelessWidget {
  const ElevationNotice({super.key, required this.live});

  final ElevationLive live;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: live,
      builder: (context, _) => AnimatedSwitcher(
        duration: KdTokens.medium,
        switchInCurve: KdTokens.curve,
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, -0.25),
              end: Offset.zero,
            ).animate(animation),
            child: child,
          ),
        ),
        child: live.noticeShown
            ? _NoticeCard(
                key: ValueKey('session-elevation-notice-${live.state.phase.name}'),
                state: live.state,
                onDismiss: live.dismiss,
              )
            : const SizedBox.shrink(key: ValueKey('session-elevation-notice-none')),
      ),
    );
  }
}

class _NoticeCard extends StatelessWidget {
  const _NoticeCard({super.key, required this.state, required this.onDismiss});

  final ElevationState state;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final (text, tone, working) = switch (state.phase) {
      ElevationPhase.waitingApproval => (l.sessionElevateWaiting, KdTone.accent, true),
      ElevationPhase.elevating => (l.sessionElevateWorking, KdTone.accent, true),
      ElevationPhase.reconnecting => (l.sessionElevateReconnecting, KdTone.accent, true),
      ElevationPhase.rejected => (l.sessionElevateRejected, KdTone.warning, false),
      ElevationPhase.administrator => (l.sessionElevateOn, KdTone.success, false),
      ElevationPhase.failed => (
        elevationFailureText(l, state.reason),
        KdTone.danger,
        false,
      ),
      _ => ('', KdTone.neutral, false),
    };
    final color = tone.foreground(t);
    final closable = !working;
    return Semantics(
      container: true,
      liveRegion: true,
      label: text,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Container(
          padding: EdgeInsetsDirectional.fromSTEB(
            14,
            closable ? 4 : 10,
            closable ? 4 : 14,
            closable ? 4 : 10,
          ),
          decoration: BoxDecoration(
            color: t.surfaceRaised.withValues(alpha: 0.97),
            borderRadius: BorderRadius.circular(KdTokens.rCard),
            border: Border.all(color: color.withValues(alpha: 0.45)),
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
              SizedBox(
                width: 18,
                height: 18,
                child: working
                    ? CircularProgressIndicator(strokeWidth: 2.2, color: color)
                    : Icon(
                        switch (state.phase) {
                          ElevationPhase.administrator => Icons.verified_user_rounded,
                          ElevationPhase.failed => Icons.error_outline_rounded,
                          _ => Icons.block_rounded,
                        },
                        size: 18,
                        color: color,
                      ),
              ),
              const SizedBox(width: 10),
              Flexible(
                child: Padding(
                  padding: EdgeInsets.symmetric(vertical: closable ? 8 : 0),
                  child: Text(
                    text,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                ),
              ),
              if (closable)
                KdIconButton(
                  key: const ValueKey('session-elevation-dismiss'),
                  icon: Icons.close_rounded,
                  tooltip: l.actionClose,
                  onPressed: onDismiss,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The badge of a session that is in administrator mode.
class ElevationBadge extends StatelessWidget {
  const ElevationBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Tooltip(
      message: l.sessionElevateBadgeTip,
      child: KdStatusPill(
        key: const ValueKey('session-elevation-badge'),
        label: l.sessionElevateBadge,
        tone: KdTone.warning,
        icon: Icons.admin_panel_settings_rounded,
      ),
    );
  }
}
