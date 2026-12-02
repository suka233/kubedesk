import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';

/// The administrator-mode request of one session, as the options sheet and the
/// notice at the top of the picture see it.
///
/// A request that is waiting, being carried out or reconnecting is told for as
/// long as it lasts. How it ended (declined, failed) is told for a while; a
/// session that already is in administrator mode says so once and keeps a badge.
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
  /// there is nothing to offer, not even a greyed-out row.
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

  /// The notice at the top of the picture is up.
  bool get noticeShown => _noticeShown;

  /// Asks the other side. A request that cannot be made throws the bridge's
  /// error; how an accepted one goes is told through [state].
  Future<void> request() => access.requestElevation();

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

/// The notice at the top of the picture that tells how the request goes: a
/// light card, never a sheet, so the session stays in use meanwhile.
class ElevationNotice extends StatelessWidget {
  const ElevationNotice({super.key, required this.live});

  final ElevationLive live;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: live,
      builder: (context, _) => AnimatedSwitcher(
        duration: KdTokens.medium,
        child: live.noticeShown
            ? Padding(
                key: ValueKey('session-elevation-notice-${live.state.phase.name}'),
                padding: const EdgeInsets.only(top: KdTokens.s8),
                child: _NoticeCard(state: live.state),
              )
            : const SizedBox(key: ValueKey('session-elevation-notice-none')),
      ),
    );
  }
}

class _NoticeCard extends StatelessWidget {
  const _NoticeCard({required this.state});

  final ElevationState state;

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
      ElevationPhase.failed => (elevationFailureText(l, state.reason), KdTone.danger, false),
      _ => ('', KdTone.neutral, false),
    };
    final color = tone.foreground(t);
    return Semantics(
      container: true,
      liveRegion: true,
      label: text,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 360),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: t.surfaceRaised.withValues(alpha: 0.96),
          borderRadius: BorderRadius.circular(KdTokens.rCard),
          border: Border.all(color: color.withValues(alpha: 0.45)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: SizedBox(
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
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                text,
                maxLines: 5,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelLarge!.copyWith(color: t.textPrimary),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
